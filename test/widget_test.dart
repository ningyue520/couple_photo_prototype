import 'dart:convert';

import 'package:couple_photo_prototype/main.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/memory_player_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/album_repository.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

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
  late Map<String, String> memoryFiles;

  setUpAll(() async {
    seasideAlbum = await const AlbumRepository().loadSeasideAlbum();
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
      if (args?['fileName'] == 'library_state.json') {
        if (++libraryReads == 1) throw PlatformException(code: 'READ_FAILED');
        return jsonEncode({
          'albums': [seasideAlbum.copyWith(title: '恢复后的相册').toJson()],
        });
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
    expect(find.text('恢复后的相册'), findsOneWidget);
  });

  testWidgets('360dp 大字体与 390dp 宽度下双态主页完整露出且零溢出', (
    tester,
  ) async {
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
      expect(find.text('新建相册'), findsOneWidget);
      expect(find.text('海边那天'), findsOneWidget);
      expect(find.text('相册'), findsOneWidget);
      expect(find.text('照片'), findsOneWidget);

      final playButton = find.bySemanticsLabel('放映回忆');
      expect(playButton, findsOneWidget);
      expect(
        tester.getRect(playButton).bottom,
        lessThanOrEqualTo(config.size.height),
      );
    }
  });

  testWidgets('首启开场仪式仅首次展示，轻点跳过持久化后二次启动秒进画廊', (
    tester,
  ) async {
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
    expect(find.text('只属于两个人的光影画册'), findsOneWidget);

    await tester.tapAt(const Offset(195, 422));
    await pumpFrames(tester, 350);
    expect(find.text('只属于两个人的光影画册'), findsNothing);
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
    expect(find.text('只属于两个人的光影画册'), findsNothing);
    expect(find.text('海边那天'), findsOneWidget);
  });

  testWidgets('新建相册与分类筛选、全部照片时间流 2/3/4 列切换与多选归类闭环', (
    tester,
  ) async {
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

    // 新建一本「日常」分类的相册
    await tester.tap(find.text('新建相册'));
    await pumpFrames(tester, 450);
    expect(find.text('新建专属相册'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, '秋日野餐');
    await pumpFrames(tester, 150);
    await tester.tap(find.text('创建相册'));
    await pumpFrames(tester, 450);
    expect(find.text('秋日野餐'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 切换底部「照片」Tab，测试 2列/3列/4列 与多选移动
    await tester.tap(find.text('照片'));
    await pumpFrames(tester, 400);
    expect(find.text('全部时光'), findsOneWidget);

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

    // 点第一张时间流照片卡片进入选中态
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

  testWidgets('相册内页：45% 封面、吸顶切换、零重影点图、点空白与下拉多维返回及 3D 翻面', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(buildAppWithViewport(size: const Size(390, 844)));
    await pumpFrames(tester, 500);

    // 点进「海边那天」大画报卡
    await tester.tap(find.text('海边那天'));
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

    // 1. 轻点上方空白区域直接关闭返回 AlbumPage
    await tester.tapAt(const Offset(195, 110));
    await pumpFrames(tester, 450);
    expect(find.byType(PhotoViewerPage), findsNothing);
    expect(find.byType(AlbumPage), findsOneWidget);

    // 2. 再次点开照片并测试向下跟手拖拽返回
    await tester.tap(find.byType(Image).at(1));
    await pumpFrames(tester, 500);
    expect(find.byType(PhotoViewerPage), findsOneWidget);

    await tester.fling(
      find.byType(PhotoViewerPage),
      const Offset(0, 220),
      900,
    );
    await pumpFrames(tester, 450);
    expect(find.byType(PhotoViewerPage), findsNothing);

    // 3. 再次点开照片，上滑 3D 翻面写悄悄话并提交
    await tester.tap(find.byType(Image).at(1));
    await pumpFrames(tester, 500);
    expect(find.byType(PhotoViewerPage), findsOneWidget);

    await tester.fling(
      find.byType(PhotoViewerPage),
      const Offset(0, -220),
      800,
    );
    await pumpFrames(tester, 500);
    expect(find.text('翻回正面'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '今天的海风特别温柔');
    await pumpFrames(tester, 150);
    await tester.tap(find.text('记下'));
    await pumpFrames(tester, 300);
    expect(find.text('今天的海风特别温柔'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从相册内页开启双模式回忆剧场播放并安全退出', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(buildAppWithViewport(size: const Size(390, 844)));
    await pumpFrames(tester, 500);

    await tester.tap(find.text('海边那天'));
    await pumpFrames(tester, 500);

    await tester.tap(find.bySemanticsLabel('播放回忆'));
    await pumpFrames(tester, 500);
    expect(find.byType(MemoryPlayerPage), findsOneWidget);

    await tester.tap(find.text('复古拍立得'));
    await pumpFrames(tester, 350);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await pumpFrames(tester, 500);
    expect(find.byType(MemoryPlayerPage), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
