import 'dart:io';

import 'package:couple_photo_prototype/main.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/memory_player_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/card_swap_stack.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

const _storageChannel = MethodChannel('couple_photo_prototype/storage');

Future<void> pumpFrames(WidgetTester tester, [int totalMs = 450]) async {
  await tester.pump();
  const step = Duration(milliseconds: 50);
  final count = (totalMs / 50).ceil();
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;

  late AlbumModel seasideAlbum;
  late Directory testPhotoDir;
  late Map<String, String> memoryFiles;

  setUpAll(() async {
    testPhotoDir = await Directory.systemTemp.createTemp('widget_test_photos_');
    seasideAlbum = await createTempSeasideAlbum(testPhotoDir);
  });

  tearDownAll(() async {
    if (await testPhotoDir.exists()) {
      await testPhotoDir.delete(recursive: true);
    }
  });

  setUp(() {
    memoryFiles = <String, String>{};
    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = call.arguments as Map<dynamic, dynamic>?;
      final fileName = (args?['fileName'] as String?) ?? 'default';
      if (call.method == 'read') {
        return memoryFiles[fileName];
      }
      if (call.method == 'write') {
        memoryFiles[fileName] = args!['content'] as String;
        return true;
      }
      return null;
    });
  });

  tearDown(() {
    GlassToast.dismiss();
    messenger.setMockMethodCallHandler(_storageChannel, null);
  });

  Widget buildAppWithViewport({
    required Size size,
    double textScale = 1.0,
    bool disableAnimations = false,
    bool skipIntro = true,
    AlbumLibraryStore? libraryStoreOverride,
  }) {
    return MediaQuery(
      data: MediaQueryData(
        size: size,
        textScaler: TextScaler.linear(textScale),
        disableAnimations: disableAnimations,
      ),
      child: CouplePhotoApp(
        albumOverride: seasideAlbum,
        libraryStoreOverride: libraryStoreOverride,
        skipIntro: skipIntro,
      ),
    );
  }

  testWidgets('读取既有相册失败时保留数据，重试成功后打开画廊', (tester) async {
    var libraryReads = 0;
    var writes = 0;
    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      if (call.method == 'write') {
        writes++;
        return true;
      }
      final args = call.arguments as Map<Object?, Object?>?;
      if (args?['fileName'] == 'library_state.json' && libraryReads++ == 0) {
        throw PlatformException(code: 'READ_FAILED');
      }
      return null;
    });

    await tester.pumpWidget(
      buildAppWithViewport(size: const Size(390, 844), disableAnimations: true),
    );
    await pumpFrames(tester, 500);
    expect(find.text('海边那天'), findsNothing);
    expect(writes, 0);

    await tester.tap(find.text('重试'));
    await pumpFrames(tester, 200);
    expect(libraryReads, 2);
    expect(find.text('海边那天'), findsOneWidget);
  });

  testWidgets('360dp 大字体与 390dp 宽度下新首页完整露出且零溢出', (tester) async {
    for (final config in <({Size size, double scale})>[
      (size: const Size(360, 740), scale: 1.0),
      (size: const Size(360, 680), scale: 1.3),
      (size: const Size(390, 844), scale: 1.0),
    ]) {
      tester.view.physicalSize = config.size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        buildAppWithViewport(size: config.size, textScale: config.scale),
      );
      await pumpFrames(tester, 500);

      expect(tester.takeException(), isNull);
      expect(find.text('与你同框'), findsOneWidget);
      expect(find.bySemanticsLabel('搜索回忆'), findsOneWidget);
      expect(find.bySemanticsLabel('切换主题氛围'), findsOneWidget);
      expect(find.bySemanticsLabel('新建或导入'), findsOneWidget);
      final featuredTitle = find.descendant(
        of: find.byKey(const Key('desk_main_frame_stage')),
        matching: find.text('海边那天'),
      );
      expect(featuredTitle, findsOneWidget);
      expect(find.text('相册'), findsOneWidget);
      expect(find.text('照片'), findsOneWidget);
      expect(find.text('拾光'), findsOneWidget);

      // V8.0 首页减负：彻底移除相册卡片右下角深色大圆 ▶ 播放按钮
      expect(find.bySemanticsLabel('放映回忆'), findsNothing);
      expect(
        tester.getRect(featuredTitle).bottom,
        lessThanOrEqualTo(config.size.height),
      );
    }
  });

  testWidgets('首启开场仪式仅首次展示，轻点跳过持久化后二次启动秒进画廊', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store1 = AlbumLibraryStore();
    addTearDown(store1.dispose);

    await tester.pumpWidget(
      buildAppWithViewport(
        size: const Size(390, 844),
        skipIntro: false,
        libraryStoreOverride: store1,
      ),
    );
    await pumpFrames(tester, 250);
    expect(find.text('珍藏此刻的光影画册'), findsOneWidget);

    await tester.tapAt(const Offset(195, 422));
    await pumpFrames(tester, 350);
    expect(find.text('珍藏此刻的光影画册'), findsNothing);
    expect(store1.hasSeenIntro, isTrue);
    await store1.flush();

    // 二次冷启动：即使不设 skipIntro，也因为 hasSeenIntro == true 直接跳过开场
    final store2 = AlbumLibraryStore();
    addTearDown(store2.dispose);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      buildAppWithViewport(
        size: const Size(390, 844),
        skipIntro: false,
        libraryStoreOverride: store2,
      ),
    );
    await pumpFrames(tester, 300);
    expect(find.text('珍藏此刻的光影画册'), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const Key('desk_main_frame_stage')),
        matching: find.text('海边那天'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('category glide keeps canceled drags and resets a departed page',
      (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final libraryStore = AlbumLibraryStore();
    addTearDown(libraryStore.dispose);

    await tester.pumpWidget(
      buildAppWithViewport(
        size: const Size(390, 844),
        libraryStoreOverride: libraryStore,
      ),
    );
    await pumpFrames(tester, 450);

    for (var i = 0; i < 6; i++) {
      libraryStore.createAlbum(title: 'Trip $i', category: '旅行');
    }
    await pumpFrames(tester, 500);
    final pager = find.byType(PageView);
    final controller = tester.widget<PageView>(pager).controller!;
    final travelPage = find.byKey(const PageStorageKey<String>('cat_scroll_旅行'));
    await tester.drag(pager, const Offset(-240, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    expect(controller.page, inExclusiveRange(0.6, 0.999));
    await pumpFrames(tester, 450);
    final list = tester.widget<CustomScrollView>(travelPage).controller!;
    final deck = find.descendant(of: travelPage, matching: find.byType(CardSwapStack));
    await tester.tap(deck);
    await pumpFrames(tester, 650);
    expect(find.textContaining('2 / 9'), findsOneWidget);
    // A partial reversal keeps the current category's reading position.
    list.jumpTo(list.position.maxScrollExtent);
    final saved = list.offset;
    expect(saved, greaterThan(0));
    await tester.drag(find.byType(PageView), const Offset(-90, 0));
    await pumpFrames(tester, 500);
    expect(controller.page, closeTo(1, 0.001));
    expect(list.offset, closeTo(saved, 0.01));

    await tester.tap(find.text('全部').first);
    await pumpFrames(tester, 550);
    expect(controller.page, closeTo(0, 0.001));
    expect(list.offset, closeTo(0, 0.01));
    await tester.drag(pager, const Offset(-250, 0));
    await pumpFrames(tester, 550);
    expect(find.textContaining('1 / 9'), findsOneWidget);
    expect(tester.widget<CustomScrollView>(travelPage).controller!.offset, 0);
    list.jumpTo(saved);
    await tester.drag(pager, const Offset(-250, 0));
    await pumpFrames(tester, 550);
    expect(controller.page, closeTo(2, 0.001));
    expect(list.offset, closeTo(0, 0.01));
  });

  testWidgets('左右滑动切换分类栏目、主题氛围切换、情侣档案与全局搜索闭环', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final libraryStore = AlbumLibraryStore();
    addTearDown(libraryStore.dispose);

    await tester.pumpWidget(
      buildAppWithViewport(
        size: const Size(390, 844),
        libraryStoreOverride: libraryStore,
      ),
    );
    await pumpFrames(tester, 450);

    // 1. 预先创建一本「日常」分类的相册，检验方式 C 分类合集卡及分类滑动
    libraryStore.createAlbum(
      title: '周末咖啡馆',
      subtitle: '拉花与晴天午后',
      category: '日常',
    );
    await pumpFrames(tester, 300);
    expect(find.text('周末咖啡馆'), findsWidgets);
    expect(
      find.byKey(const ValueKey<String>('desk_folder_stack_card_日常')),
      findsOneWidget,
    );

    // 2. 向左滑动 PageView 切到「旅行」，只展示海边那天
    await tester.drag(find.byType(PageView), const Offset(-320, 0));
    await tester.pump();
    final controller = tester.widget<PageView>(find.byType(PageView)).controller!;
    var previous = controller.offset;
    final remaining = controller.position.viewportDimension - previous;
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      final step = controller.offset - previous;
      expect(step / remaining, inInclusiveRange(0.0, 0.17));
      previous = controller.offset;
    }
    final travelPage = find.byKey(const PageStorageKey<String>('cat_scroll_旅行'));
    expect(travelPage, findsOneWidget);
    final list = tester.widget<CustomScrollView>(travelPage).controller!;
    final vertical = await tester.startGesture(const Offset(190, 500));
    await vertical.moveBy(const Offset(0, -32));
    await tester.pump(const Duration(milliseconds: 16));
    await vertical.moveBy(const Offset(0, -60));
    await tester.pump();
    expect(list.offset, greaterThan(0));
    await vertical.up();
    await pumpFrames(tester, 700);
    expect(tester.getTopLeft(travelPage).dx.abs(), lessThan(5.0));
    expect(
      find.descendant(of: travelPage, matching: find.text('海边那天')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: travelPage, matching: find.text('周末咖啡馆')),
      findsNothing,
    );

    // Swiping commits locally. Tapping the original tab must still navigate.
    await tester.tap(find.text('全部').first);
    await pumpFrames(tester, 500);
    expect(controller.page, closeTo(0, 0.001));
    await tester.drag(find.byType(PageView), const Offset(-320, 0));
    await pumpFrames(tester, 500);
    expect(controller.page, closeTo(1, 0.001));

    // 3. 继续向左滑动切到「日常」，展示周末咖啡馆
    await tester.drag(find.byType(PageView), const Offset(-320, 0));
    await pumpFrames(tester, 700);
    final dailyPage = find.byKey(const PageStorageKey<String>('cat_scroll_日常'));
    expect(dailyPage, findsOneWidget);
    expect(tester.getTopLeft(dailyPage).dx.abs(), lessThan(5.0));
    expect(
      find.descendant(of: dailyPage, matching: find.text('周末咖啡馆')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dailyPage, matching: find.text('海边那天')),
      findsNothing,
    );

    // 4. 向右滑回「旅行」再滑回「全部」
    await tester.drag(find.byType(PageView), const Offset(320, 0));
    await pumpFrames(tester, 700);
    await tester.drag(find.byType(PageView), const Offset(320, 0));
    await pumpFrames(tester, 700);
    final allPage = find.byKey(const PageStorageKey<String>('cat_scroll_全部'));
    expect(allPage, findsOneWidget);
    expect(tester.getTopLeft(allPage).dx.abs(), lessThan(5.0));
    expect(
      find.descendant(of: allPage, matching: find.text('海边那天')),
      findsOneWidget,
    );

    // 5. 点击主题画板入口，切换海盐晴空与晚风映室两套深度主题并关闭画板
    expect(libraryStore.themeAtmosphere, ThemeAtmosphere.adaptive);
    await tester.tap(find.bySemanticsLabel('切换主题氛围'));
    await pumpFrames(tester, 350);
    expect(find.byKey(const Key('theme_palette_sheet')), findsOneWidget);
    await tester.tap(find.byKey(const Key('theme_option_sea_salt')));
    await pumpFrames(tester, 300);
    expect(libraryStore.themeAtmosphere, ThemeAtmosphere.morningLight);

    final eveningOption = find.byKey(
      const Key('theme_option_evening_cinema'),
    );
    await tester.ensureVisible(eveningOption);
    await pumpFrames(tester, 200);
    await tester.tap(eveningOption);
    await pumpFrames(tester, 300);
    expect(libraryStore.themeAtmosphere, ThemeAtmosphere.velvetDark);

    await tester.tap(find.byKey(const Key('theme_palette_close_btn')));
    await pumpFrames(tester, 350);
    expect(find.byKey(const Key('theme_palette_sheet')), findsNothing);

    // 6. 打开瘦身版 B 轻分段半屏面板（V11.1 单人未配对态顶栏展示「我的画册」），验证中文日期选择器并保存签名
    await tester.tap(find.text('我的画册'));
    await pumpFrames(tester, 350);
    expect(find.byKey(const Key('couple_anniversary_sheet')), findsOneWidget);
    expect(find.byKey(const Key('couple_tab_profile')), findsOneWidget);

    // 切至「纪念日」Tab 点「+ 添加」验证中文日期选择器
    await tester.tap(find.byKey(const Key('couple_tab_anniversaries')));
    await pumpFrames(tester, 250);
    await tester.tap(find.byKey(const Key('anniversary_add_btn')));
    await pumpFrames(tester, 350);
    await tester.tap(find.byKey(const Key('anniversary_date_picker_row')));
    await pumpFrames(tester, 350);
    expect(find.text('选择相爱纪念日'), findsOneWidget);
    expect(find.text('取消'), findsWidgets);
    expect(find.text('确定'), findsOneWidget);
    expect(find.text('Select date'), findsNothing);
    expect(find.text('Cancel'), findsNothing);
    expect(find.text('OK'), findsNothing);
    await tester.tap(find.text('取消').last);
    await pumpFrames(tester, 300);
    // 关闭二级纪念日编辑弹层，切回「双人档案」Tab 保存签名
    Navigator.of(
      tester.element(find.byKey(const Key('anniversary_editor_sheet'))),
    ).pop();
    await pumpFrames(tester, 300);
    await tester.tap(find.byKey(const Key('couple_tab_profile')));
    await pumpFrames(tester, 250);

    await tester.enterText(
      find.byKey(const Key('couple_profile_signature_input')),
      '每一帧都是偏爱',
    );
    await pumpFrames(tester, 150);
    await tester.tap(find.byKey(const Key('couple_profile_save_btn')));
    await pumpFrames(tester, 300);
    expect(libraryStore.coupleSignature, '每一帧都是偏爱');

    // 7. 打开全局回忆搜索，输入关键字检索相册与瞬间
    await tester.tap(find.bySemanticsLabel('搜索回忆'));
    await pumpFrames(tester, 350);
    await tester.enterText(find.byType(TextField), '海边');
    await pumpFrames(tester, 250);
    expect(find.textContaining('匹配的影集'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await pumpFrames(tester, 300);

    // 8. 切换到空分类「纪念日」上拉回弹不悬停，且从「照片」切回仍保持在「纪念日」
    await tester.tap(find.text('纪念日'));
    await pumpFrames(tester, 500);
    final annivPage = find.byKey(const PageStorageKey<String>('cat_scroll_纪念日'));
    expect(annivPage, findsOneWidget);
    await tester.fling(annivPage, const Offset(0, -240), 900);
    await pumpFrames(tester, 700);
    final annivScrollState = tester.state<ScrollableState>(
      find.descendant(of: annivPage, matching: find.byType(Scrollable)),
    );
    expect(annivScrollState.position.pixels, closeTo(0.0, 1.0));
    expect(find.text('「纪念日」里还没有相册'), findsOneWidget);

    await tester.tap(find.text('照片'));
    await pumpFrames(tester, 350);
    await tester.tap(find.text('相册'));
    await pumpFrames(tester, 400);
    expect(tester.getTopLeft(annivPage).dx.abs(), lessThan(5.0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('新建相册与全部照片时间流筛选、2/3/4 列切换及多选归类闭环', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final libraryStore = AlbumLibraryStore();
    addTearDown(libraryStore.dispose);

    await tester.pumpWidget(
      buildAppWithViewport(
        size: const Size(390, 844),
        libraryStoreOverride: libraryStore,
      ),
    );
    await pumpFrames(tester, 450);

    // 通过底部 Dock「+」->「新建一本相册」新建「秋日野餐」
    await tester.tap(find.bySemanticsLabel('新建或导入'));
    await pumpFrames(tester, 350);
    await tester.tap(find.text('新建一本相册'));
    await pumpFrames(tester, 400);
    expect(find.text('新建专属相册'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, '秋日野餐');
    await pumpFrames(tester, 150);
    await tester.tap(find.text('创建相册'));
    await pumpFrames(tester, 450);
    expect(find.text('秋日野餐'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 切换底部「照片」Tab，测试筛选胶囊、2列/3列/4列 与多选移动
    await tester.tap(find.text('照片'));
    await pumpFrames(tester, 400);
    expect(find.text('全部时光'), findsOneWidget);

    await tester.ensureVisible(find.text('心动精选'));
    await tester.tap(find.text('心动精选'));
    await pumpFrames(tester, 250);
    await tester.ensureVisible(find.text('有悄悄话'));
    await tester.tap(find.text('有悄悄话'));
    await pumpFrames(tester, 250);
    await tester.ensureVisible(find.text('全部'));
    await tester.tap(find.text('全部'));
    await pumpFrames(tester, 250);

    await tester.tap(find.text('2列'));
    await pumpFrames(tester, 250);
    await tester.tap(find.text('4列'));
    await pumpFrames(tester, 250);
    await tester.tap(find.text('3列'));
    await pumpFrames(tester, 250);
    expect(tester.takeException(), isNull);

    // 开启多选并选中一张照片移入「秋日野餐」
    await tester.tap(find.text('选择'));
    await pumpFrames(tester, 250);
    expect(find.text('移入相册'), findsOneWidget);

    await tester.tap(find.byType(Image).first);
    await pumpFrames(tester, 200);
    expect(find.text('已选 1 帧'), findsOneWidget);

    await tester.tap(find.text('移入相册'));
    await pumpFrames(tester, 400);
    await tester.tap(find.text('秋日野餐').last);
    await pumpFrames(tester, 400);

    final picnicAlbum = libraryStore.albums.firstWhere(
      (a) => a.title == '秋日野餐',
    );
    expect(picnicAlbum.photos.length, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('相册内页、零重影点图、多维返回、3D 翻面及双版式明信片导出预览', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(buildAppWithViewport(size: const Size(390, 844)));
    await pumpFrames(tester, 500);

    // 点进「海边那天」大画报卡
    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('desk_main_frame_stage')),
        matching: find.text('海边那天'),
      ),
    );
    await pumpFrames(tester, 500);
    expect(find.byType(AlbumPage), findsOneWidget);

    // 验证吸顶「画册 | 网格」切换正常
    expect(find.text('画册'), findsOneWidget);
    expect(find.text('网格'), findsOneWidget);
    await tester.tap(find.text('网格'));
    await pumpFrames(tester, 350);
    await tester.tap(find.text('画册'));
    await pumpFrames(tester, 350);

    // 点击画册流内第一张图片，验证进入 PhotoViewerPage
    final firstPhotoCaption = seasideAlbum.photos.first.caption;
    expect(find.text(firstPhotoCaption), findsWidgets);
    await tester.tap(find.byType(Image).at(1));
    await pumpFrames(tester, 500);
    expect(find.byType(PhotoViewerPage), findsOneWidget);

    // 1. V11.5 极净手势契约：轻点上方留白仅切换纯净模式绝不误退看图页，再点恢复，点返回钮退出
    await tester.tapAt(const Offset(195, 110));
    await pumpFrames(tester, 450);
    expect(find.byType(PhotoViewerPage), findsOneWidget);
    expect(find.byKey(const Key('viewer_orientation_lock_btn')), findsNothing);

    await tester.tapAt(const Offset(195, 110));
    await pumpFrames(tester, 450);
    expect(find.byType(PhotoViewerPage), findsOneWidget);
    expect(find.byKey(const Key('viewer_orientation_lock_btn')), findsOneWidget);

    await tester.tap(find.byTooltip('返回'));
    await pumpFrames(tester, 750);
    expect(find.byType(PhotoViewerPage), findsNothing);
    expect(find.byType(AlbumPage), findsOneWidget);

    // 2. 再次点开照片并测试向下跟手拖拽返回
    await tester.tap(find.byType(Image).at(1));
    await pumpFrames(tester, 500);
    expect(find.byType(PhotoViewerPage), findsOneWidget);

    await tester.fling(find.byType(PhotoViewerPage), const Offset(0, 220), 900);
    await pumpFrames(tester, 450);
    expect(find.byType(PhotoViewerPage), findsNothing);

    // 3. 再次点开照片，验证用户拍板 A1：移除 ✨ N 无限计数钮，底栏唯一实心红心二态收藏开关，
    //    并验证上滑 3D 翻面写悄悄话、导出预览及从上往下拉翻回正面
    await tester.tap(find.byType(Image).at(1));
    await pumpFrames(tester, 500);
    expect(find.byType(PhotoViewerPage), findsOneWidget);

    final initialHearts = seasideAlbum.photos.first.initialHearts;
    expect(
      find.bySemanticsLabel('点亮心动微光，当前 $initialHearts 次'),
      findsNothing,
    );
    final favHeartBtn = find.byKey(const Key('viewer_dual_favorite_heart_btn'));
    expect(favHeartBtn, findsOneWidget);
    expect(
      find.descendant(
        of: favHeartBtn,
        matching: find.byIcon(Icons.favorite_border_rounded),
      ),
      findsOneWidget,
    );

    await tester.tap(favHeartBtn);
    await pumpFrames(tester, 300);
    final filledHeart = tester.widget<Icon>(
      find.descendant(
        of: favHeartBtn,
        matching: find.byIcon(Icons.favorite_rounded),
      ),
    );
    expect(filledHeart.color, const Color(0xFFE05263));

    await tester.tap(favHeartBtn);
    await pumpFrames(tester, 300);
    expect(
      find.descendant(
        of: favHeartBtn,
        matching: find.byIcon(Icons.favorite_border_rounded),
      ),
      findsOneWidget,
    );

    await tester.fling(
      find.byType(PhotoViewerPage),
      const Offset(0, -220),
      800,
    );
    await pumpFrames(tester, 500);
    expect(find.text('下拉翻回正面'), findsOneWidget);
    expect(find.text('翻回正面'), findsNothing);

    await tester.enterText(find.byType(TextField), '今天的海风特别温柔');
    await pumpFrames(tester, 150);
    await tester.tap(find.text('记下'));
    await pumpFrames(tester, 300);
    expect(find.text('今天的海风特别温柔'), findsOneWidget);

    // 打开「导出明信片」双版式预览并切换经典拍立得 / 杂志胶片卡
    await tester.tap(find.bySemanticsLabel('导出明信片'));
    await pumpFrames(tester, 450);
    expect(find.text('制作回忆明信片'), findsOneWidget);
    expect(find.text('经典拍立得'), findsOneWidget);
    expect(find.text('杂志胶片卡'), findsOneWidget);
    expect(find.text('保存到相册'), findsOneWidget);
    expect(find.text('分享给 TA'), findsOneWidget);

    await tester.tap(find.text('杂志胶片卡'));
    await pumpFrames(tester, 350);

    // 关闭明信片导出面板并从上往下拉 3D 翻回正面
    Navigator.of(tester.element(find.text('制作回忆明信片'))).pop();
    await pumpFrames(tester, 400);
    await tester.fling(
      find.byType(PhotoViewerPage),
      const Offset(0, 260),
      900,
    );
    await pumpFrames(tester, 500);
    expect(find.text('下拉翻回正面'), findsNothing);
    expect(find.bySemanticsLabel('上滑翻面查看悄悄话'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从相册内页开启双模式回忆剧场播放并安全退出', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(buildAppWithViewport(size: const Size(390, 844)));
    await pumpFrames(tester, 500);

    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('desk_main_frame_stage')),
        matching: find.text('海边那天'),
      ),
    );
    await pumpFrames(tester, 500);

    // V8.0 相册页减负：撤掉封面大圆播片钮与页脚剧场大卡，保留右上角「更多」→「放映这本相册」
    expect(find.bySemanticsLabel('播放回忆'), findsNothing);
    expect(find.text('开启双模式回忆剧场'), findsNothing);

    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await pumpFrames(tester, 350);
    await tester.tap(find.byKey(const Key('album_more_play_tile')));
    await pumpFrames(tester, 500);
    expect(find.byType(MemoryPlayerPage), findsOneWidget);

    await tester.tap(find.text('复古拍立得'));
    await pumpFrames(tester, 350);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await pumpFrames(tester, 500);
    expect(find.byType(MemoryPlayerPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Bencho CardSwap 3D 叠牌抽牌联动与多相册横向宽卡在 360dp 大字体下零溢出', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 680);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final libraryStore = AlbumLibraryStore();
    addTearDown(libraryStore.dispose);

    await tester.pumpWidget(
      buildAppWithViewport(
        size: const Size(360, 680),
        textScale: 1.3,
        libraryStoreOverride: libraryStore,
      ),
    );
    await pumpFrames(tester, 450);

    // 创建 3 本次级相册（共 4 本），其中第一本含 2 张照片以验证 CardSwap 叠牌抽牌联动
    final twoPhotos = seasideAlbum.photos.take(2).toList(growable: false);
    libraryStore.createAlbum(
      title: '午后咖啡馆',
      subtitle: '拿铁与窗边晴光',
      category: '日常',
      initialPhotos: twoPhotos,
    );
    libraryStore.createAlbum(title: '秋日山野', category: '旅行');
    libraryStore.createAlbum(title: '冬日火锅', category: '美食');
    await pumpFrames(tester, 400);

    // V8.0-M4：点击「日常」方式 C 分类合集卡进入「日常」融合版，验证左侧 CardSwapStack 在 360dp @1.3x 抽牌联动零溢出
    final dailyFolderCard = find.byKey(
      const ValueKey<String>('desk_folder_stack_card_日常'),
    );
    final galleryScroll = find.byWidgetPredicate(
      (widget) => widget is Scrollable && widget.axisDirection == AxisDirection.down,
    ).first;
    await tester.scrollUntilVisible(
      dailyFolderCard,
      120,
      scrollable: galleryScroll,
    );
    await pumpFrames(tester, 240);
    await tester.tap(dailyFolderCard);
    await pumpFrames(tester, 520);

    final previewStack = find.byWidgetPredicate(
      (widget) =>
          widget is CardSwapStack &&
          widget.photos.length == 2 &&
          widget.photos.first.id == twoPhotos.first.id,
    );
    expect(previewStack, findsOneWidget);
    expect(find.text('1 / 2 帧'), findsOneWidget);
    expect(find.text('日常光影集'), findsOneWidget);

    // 轻点 CardSwap 叠牌切换下一张照片，下方帧数序号实时联动
    await tester.tap(
      find.descendant(
        of: previewStack,
        matching: find.bySemanticsLabel('切换预览照片'),
      ).hitTestable(),
    );
    await pumpFrames(tester, 700);
    expect(find.text('2 / 2 帧'), findsOneWidget);

    expect(tester.takeException(), isNull);
  });

  testWidgets('首页全部页展示往年今日时光胶囊并支持点击直达看图页', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final now = DateTime.now();
    final targetYear = (now.month == 2 && now.day == 29)
        ? now.year - 4
        : now.year - 1;
    final lastYearDate =
        '${targetYear.toString().padLeft(4, '0')}.${now.month.toString().padLeft(2, '0')}.${now.day.toString().padLeft(2, '0')}';
    final lastYearTs = DateTime(
      targetYear,
      now.month,
      now.day,
      18,
      30,
    ).millisecondsSinceEpoch;
    final capsuleAlbum = seasideAlbum.copyWith(
      photos: <PhotoItem>[
        seasideAlbum.photos.first.copyWith(
          dateLabel: lastYearDate,
          timeLabel: '18:30',
          takenAtMs: lastYearTs,
          takenTimeSource: 'exif',
        ),
        ...seasideAlbum.photos.skip(1),
      ],
    );
    final capsuleStore = AlbumLibraryStore();
    await capsuleStore.load(initialSeedAlbum: capsuleAlbum);
    addTearDown(capsuleStore.dispose);

    await tester.pumpWidget(
      buildAppWithViewport(
        size: const Size(390, 844),
        libraryStoreOverride: capsuleStore,
      ),
    );
    await pumpFrames(tester, 450);

    final capsuleCard = find.byKey(const Key('home_memories_capsule'));
    expect(capsuleCard, findsOneWidget);
    expect(find.text('往年今日'), findsOneWidget);

    await tester.tap(find.text('往年今日'));
    await pumpFrames(tester, 550);
    expect(find.byType(PhotoViewerPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
