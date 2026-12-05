import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/collage_template_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/editorial_collage_studio_page.dart';
import 'package:couple_photo_prototype/pages/home/home_moments_tab.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/pages/time_curtain_compare_page.dart';
import 'package:couple_photo_prototype/pages/time_frame_camera_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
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
const MethodChannel _cameraChannel = MethodChannel(
  'couple_photo_prototype/camera',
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
  late String photoPathA;
  late String photoPathB;
  late String photoPathC;
  late String composedPath;
  late Map<String, String> memoryFiles;
  late List<MethodCall> mediaCalls;
  late List<MethodCall> cameraCalls;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('v80_m2_collage_hooks_');
    photoPathA = await writeTempTestPhoto(tempDir);
    photoPathB = '${tempDir.path}${Platform.pathSeparator}photo_b.png';
    photoPathC = '${tempDir.path}${Platform.pathSeparator}photo_c.png';
    composedPath = '${tempDir.path}${Platform.pathSeparator}composed_pair.png';
    await File(photoPathA).copy(photoPathB);
    await File(photoPathA).copy(photoPathC);
    await File(photoPathA).copy(composedPath);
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
    mediaCalls = <MethodCall>[];
    cameraCalls = <MethodCall>[];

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
      if (call.method == 'consumePendingDeepLink') return null;
      return true;
    });

    messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
      mediaCalls.add(call);
      switch (call.method) {
        case 'listPendingImports':
          return const <Object?>[];
        case 'saveFileToGallery':
        case 'shareFile':
          return <String, Object?>{'ok': true};
        case 'deletePhotoFile':
        case 'acknowledgeImport':
          return true;
        default:
          return null;
      }
    });

    messenger.setMockMethodCallHandler(_cameraChannel, (call) async {
      cameraCalls.add(call);
      switch (call.method) {
        case 'checkPermission':
        case 'requestPermission':
          return <String, Object?>{'status': 'denied'};
        case 'closeCamera':
          return true;
        case 'composeRemotePair':
          final args = call.arguments as Map<dynamic, dynamic>;
          final saveToLibrary = args['saveToLibrary'] == true;
          if (saveToLibrary) {
            return <String, Object?>{
              'ok': true,
              'record': <String, Object?>{
                'path': composedPath,
                'width': 1200,
                'height': 800,
                'aspectHint': 'landscape',
                'dateLabel': '2026.05.20',
                'timeLabel': '18:30',
                'mediaType': 'still',
              },
            };
          }
          return <String, Object?>{
            'ok': true,
            'filePath': composedPath,
          };
        default:
          return <String, Object?>{'ok': false};
      }
    });
  });

  tearDown(() {
    GlassToast.dismiss();
    for (final ch in <MethodChannel>[
      _storageChannel,
      _hapticsChannel,
      _mediaChannel,
      _cameraChannel,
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
      title: '海边夏夜卷',
      subtitle: '日光与温柔',
      date: todayStr,
      category: '旅行',
      isPinned: true,
      initialPhotos: <PhotoItem>[
        PhotoItem(
          id: 'p_origin_2023',
          assetPath: photoPathA,
          timeLabel: '16:10',
          dateLabel: todayStr,
          caption: '2023 年海边旧照',
          aspectHint: 'landscape',
          location: '南澳海边',
          initialHearts: 4,
        ),
        PhotoItem(
          id: 'p_revisit_2026',
          assetPath: photoPathB,
          timeLabel: '17:20',
          dateLabel: todayStr,
          caption: '2026 年故地重拍',
          aspectHint: 'portrait',
          location: '南澳海边',
          initialHearts: 5,
          pairedOriginPhotoId: 'p_origin_2023',
          pairKind: 'time_revisit',
        ),
        PhotoItem(
          id: 'p_third_frame',
          assetPath: photoPathC,
          timeLabel: '18:40',
          dateLabel: todayStr,
          caption: '晚风与汽水',
          aspectHint: 'portrait',
          location: '灯塔步道',
          initialHearts: 2,
        ),
        PhotoItem(
          id: 'p_trashed_secret',
          assetPath: photoPathC,
          timeLabel: '19:00',
          dateLabel: todayStr,
          caption: '回收站隐私照',
          aspectHint: 'portrait',
          location: '绝不露出',
        ),
      ],
    );

    // 软删第 4 张照至回收站，用于验证拼图选图与时光对比均严格隔离回收站
    final albumId = lib.albums.first.albumId;
    await lib.softDeletePhotos(
      albumId: albumId,
      photoIds: const <String>['p_trashed_secret'],
    );
    lib.clearRecentlyAddedMarkers();
    return (lib: lib, mem: mem, rit: rit);
  }

  testWidgets('1. 高定出片排版工坊：4模板 + 5纯色换底 + 标题编辑 + 回收站隔离选图 + 柔光同框入库 + 临时文件导出', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'EditorialCollageStudioFullFlow', () async {
      final stores = await createStores();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      addTearDown(stores.rit.dispose);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );
      final allEntries = stores.lib.allPhotoEntries();
      final initialEntries = allEntries.take(2).toList();
      final extraEntry = allEntries[2];

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(390, 844),
          textScale: 1.0,
          child: EditorialCollageStudioPage(
            theme: theme,
            libraryStore: stores.lib,
            initialEntries: initialEntries,
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      expect(find.byKey(const Key('editorial_collage_studio_page')), findsOneWidget);
      expect(find.byKey(const Key('collage_canvas_editorial')), findsOneWidget);

      // 切换 5 套阳光桌面纯色画布主题圆点
      for (final themeId in GalleryThemeId.values) {
        await tester.tap(
          find.byKey(ValueKey<String>('collage_theme_${themeId.storageValue}')),
        );
        await _pumpFrames(tester, 120);
      }

      // 打开文字编辑弹层修改标题与短句
      await tester.tap(find.byKey(const Key('collage_edit_text_btn')));
      await _pumpFrames(tester, 300);
      expect(find.byKey(const Key('collage_text_editor_sheet')), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('collage_title_input')),
        '盛夏同框特刊',
      );
      await tester.tap(find.byKey(const Key('collage_text_apply_btn')));
      await _pumpFrames(tester, 300);
      expect(find.text('盛夏同框特刊'), findsOneWidget);

      // 打开公开相册内置选图：确认回收站照片 p_trashed_secret 绝不露出
      await tester.tap(find.byKey(const Key('collage_pick_photos_btn')));
      await _pumpFrames(tester, 300);
      expect(find.byKey(const Key('collage_public_photo_picker')), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('collage_picker_photo_p_trashed_secret')),
        findsNothing,
      );
      expect(
        find.byKey(ValueKey<String>('collage_picker_photo_${extraEntry.photo.id}')),
        findsOneWidget,
      );
      // 追加第 3 张，确认应用
      await tester.tap(
        find.byKey(ValueKey<String>('collage_picker_photo_${extraEntry.photo.id}')),
      );
      await _pumpFrames(tester, 120);
      await tester.tap(find.byKey(const Key('collage_picker_confirm_btn')));
      await _pumpFrames(tester, 480);
      expect(find.byKey(const Key('collage_public_photo_picker')), findsNothing);

      // 依次切换 4 套模板：胶片长卷 -> 拍立得 -> 已有旧照同框
      for (final kind in <CollageTemplateKind>[
        CollageTemplateKind.filmRoll35mm,
        CollageTemplateKind.polaroidDesk,
        CollageTemplateKind.remoteOldPhotoComposite,
      ]) {
        final tabFinder = find.byKey(ValueKey<String>('collage_tpl_${kind.id}'));
        await tester.ensureVisible(tabFinder);
        await tester.tap(tabFinder);
        await _pumpFrames(tester, 200);
      }

      // 模板 4（已有旧照同框）：切换中心柔光羽化、互换左右、点击「存入相册」
      expect(
        find.byKey(const ValueKey<String>('collage_remote_mode_feather_blend')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('collage_remote_mode_feather_blend')),
      );
      await _pumpFrames(tester, 160);
      await tester.tap(find.byKey(const Key('collage_remote_swap_btn')));
      await _pumpFrames(tester, 160);

      final beforeCount = stores.lib.albums.first.photos.length;
      await tester.tap(find.byKey(const Key('collage_save_to_library_btn')));
      await _pumpFrames(tester, 360);
      expect(
        cameraCalls.any((c) => c.method == 'composeRemotePair'),
        isTrue,
        reason: '模板 4 存入相册应调用原生 composeRemotePair',
      );
      expect(stores.lib.albums.first.photos.length, beforeCount + 1);

      // 切回模板 1（极简杂志刊），点击「保存相册」与「分享给 TA」校验走临时文件路径零 OOM
      final spreadTab = find.byKey(
        ValueKey<String>('collage_tpl_${CollageTemplateKind.editorialSpread.id}'),
      );
      await tester.ensureVisible(spreadTab);
      await tester.tap(spreadTab);
      await _pumpFrames(tester, 200);
      Future<void> waitForMediaCall(String method) async {
        for (var i = 0; i < 12; i++) {
          if (mediaCalls.any((c) => c.method == method)) return;
          await tester.pump(const Duration(milliseconds: 50));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
        }
      }

      await tester.tap(find.byKey(const Key('collage_save_gallery_btn')));
      await waitForMediaCall('saveFileToGallery');
      await _pumpFrames(tester, 240);
      final saveCall = mediaCalls.where((c) => c.method == 'saveFileToGallery');
      expect(saveCall, isNotEmpty);
      final savedFilePath =
          (saveCall.first.arguments as Map<dynamic, dynamic>)['filePath']
              as String;
      expect(savedFilePath.contains('shared_postcards'), isTrue);

      await tester.tap(find.byKey(const Key('collage_share_btn')));
      await waitForMediaCall('shareFile');
      await _pumpFrames(tester, 240);
      expect(mediaCalls.any((c) => c.method == 'shareFile'), isTrue);
    });
  });

  testWidgets('2. 首页 (+) 一级直达跨时空同框与高定拼图，照片 Tab & 相册页多选 2-6 张显隐拼图钮', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'HomeAndAlbumCollageHooks', () async {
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

      // 点底部 (+)：确认一级直达出现「跨时空同框拍摄」与「高定出片拼图」
      await tester.tap(find.byKey(const Key('dock_plus_btn')));
      await _pumpFrames(tester, 320);
      expect(find.byKey(const Key('plus_action_time_frame_camera')), findsOneWidget);
      expect(find.byKey(const Key('plus_action_editorial_collage')), findsOneWidget);

      // 点击「高定出片拼图」1 步直达 EditorialCollageStudioPage
      await tester.tap(find.byKey(const Key('plus_action_editorial_collage')));
      await _pumpFrames(tester, 450);
      expect(find.byType(EditorialCollageStudioPage), findsOneWidget);
      Navigator.of(tester.element(find.byType(EditorialCollageStudioPage))).pop();
      await _pumpFrames(tester, 360);

      // 再次点 (+) -> 点击「跨时空同框拍摄」1 步直达 TimeFrameCameraPage
      await tester.tap(find.byKey(const Key('dock_plus_btn')));
      await _pumpFrames(tester, 320);
      await tester.tap(find.byKey(const Key('plus_action_time_frame_camera')));
      await _pumpFrames(tester, 450);
      expect(find.byType(TimeFrameCameraPage), findsOneWidget);
      Navigator.of(tester.element(find.byType(TimeFrameCameraPage))).pop();
      await _pumpFrames(tester, 360);

      // 进相册详情页 -> 切网格 -> 多选 1 张时不显示拼图，选 2 张时显示拼图并直达工坊
      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('desk_main_frame_stage')),
          matching: find.text('海边夏夜卷'),
        ),
      );
      await _pumpFrames(tester, 450);
      expect(find.byType(AlbumPage), findsOneWidget);

      await tester.tap(find.text('网格'));
      await _pumpFrames(tester, 260);
      await tester.drag(find.byType(CustomScrollView).first, const Offset(0, -220));
      await _pumpFrames(tester, 260);
      await tester.tap(find.text('管理'));
      await _pumpFrames(tester, 200);

      final cards = find.byType(GalleryPhotoCard).hitTestable();
      expect(cards, findsAtLeastNWidgets(2));
      await tester.tap(cards.at(0));
      await _pumpFrames(tester, 180);
      expect(find.byKey(const Key('album_selection_collage_btn')), findsNothing);

      await tester.tap(cards.at(1));
      await _pumpFrames(tester, 180);
      expect(find.byKey(const Key('album_selection_collage_btn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('album_selection_collage_btn')));
      await _pumpFrames(tester, 450);
      expect(find.byType(EditorialCollageStudioPage), findsOneWidget);
    });
  });

  testWidgets('3. PhotoViewerPage 挂点：更多菜单跨时空同框 + 有公开配对原图浮现时光对比胶囊，原图删除后严格隐藏', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'ViewerTimeCurtainAndFrameHooks', () async {
      final stores = await createStores();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      addTearDown(stores.rit.dispose);

      final entries = stores.lib.allPhotoEntries();
      final revisitIndex =
          entries.indexWhere((e) => e.photo.id == 'p_revisit_2026');
      expect(revisitIndex, greaterThanOrEqualTo(0));

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(390, 844),
          textScale: 1.0,
          child: PhotoViewerPage(
            entries: entries,
            initialIndex: revisitIndex,
            interactionStore: stores.mem,
            libraryStore: stores.lib,
            thumbnailProviders: const <String, ImageProvider>{},
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      // 公开配对原图存在时，底部浮现「拉开时光对比」胶囊并直达 TimeCurtainComparePage
      expect(find.byKey(const Key('viewer_time_curtain_pill')), findsOneWidget);
      await tester.tap(find.byKey(const Key('viewer_time_curtain_pill')));
      await _pumpFrames(tester, 450);
      expect(find.byType(TimeCurtainComparePage), findsOneWidget);
      Navigator.of(tester.element(find.byType(TimeCurtainComparePage))).pop();
      await _pumpFrames(tester, 360);

      // 打开「更多」菜单，校验「以此图跨时空同框」直达 TimeFrameCameraPage
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await _pumpFrames(tester, 350);
      expect(find.byKey(const Key('viewer_time_frame_tile')), findsOneWidget);
      await tester.tap(find.byKey(const Key('viewer_time_frame_tile')));
      await _pumpFrames(tester, 450);
      expect(find.byType(TimeFrameCameraPage), findsOneWidget);
      Navigator.of(tester.element(find.byType(TimeFrameCameraPage))).pop();
      await _pumpFrames(tester, 360);

      // 软删配对原图至回收站后，看图页「拉开时光对比」胶囊必须立刻隐藏
      await stores.lib.softDeletePhotos(
        albumId: stores.lib.albums.first.albumId,
        photoIds: const <String>['p_origin_2023'],
      );
      await _pumpFrames(tester, 260);
      expect(find.byKey(const Key('viewer_time_curtain_pill')), findsNothing);
    });
  });

  testWidgets('4. 320x568 @1.5x 极端窄屏大字零溢出压测：拼图工坊 + 拾光方案B+C周/月双态日历', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'Narrow320Scale15M2', () async {
      final stores = await createStores();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      addTearDown(stores.rit.dispose);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
      );

      // A. 高定拼图工坊 320x568 @1.5x
      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(320, 568),
          textScale: 1.5,
          child: EditorialCollageStudioPage(
            theme: theme,
            libraryStore: stores.lib,
            initialEntries: stores.lib.allPhotoEntries().take(2).toList(),
          ),
        ),
      );
      await _pumpFrames(tester, 360);
      expect(find.byKey(const Key('editorial_collage_studio_page')), findsOneWidget);

      // B. 拾光 Tab 方案 B+C 周日历 <-> 月视图 320x568 @1.5x
      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(320, 568),
          textScale: 1.5,
          child: Scaffold(
            backgroundColor: theme.canvasBase,
            body: HomeMomentsTab(
              theme: theme,
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              safeBottom: 0,
              onOpenPhotoEntries: (_, _) {},
              onPlayDayEntries: (_, _) {},
              onOpenTheaterHub: (_) {},
              onOpenWidgetStudio: () {},
              onOpenAnniversaries: () {},
              onScrollDelta: (_, _) {},
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 360);
      expect(find.byKey(const Key('moments_calendar_week_grid')), findsOneWidget);

      // 展开月历 + 点「有照」 + 收起
      await tester.tap(find.byKey(const Key('moments_calendar_expand_toggle')));
      await _pumpFrames(tester, 360);
      expect(find.byKey(const Key('moments_calendar_month_grid')), findsOneWidget);
      await tester.tap(find.byKey(const Key('moments_calendar_only_photos_toggle')));
      await _pumpFrames(tester, 200);
      await tester.tap(find.byKey(const Key('moments_calendar_drawer_handle')));
      await _pumpFrames(tester, 360);
      expect(find.byKey(const Key('moments_calendar_week_grid')), findsOneWidget);
    });
  });
}
