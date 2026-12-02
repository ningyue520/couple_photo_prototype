import 'package:couple_photo_prototype/main.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_repository.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AlbumModel seasideAlbum;

  setUpAll(() async {
    seasideAlbum = await const AlbumRepository().loadSeasideAlbum();
  });

  Widget buildAppWithViewport({
    required Size size,
    double textScale = 1.0,
    bool disableAnimations = false,
    bool skipIntro = true,
  }) {
    return MediaQuery(
      data: MediaQueryData(
        size: size,
        textScaler: TextScaler.linear(textScale),
        disableAnimations: disableAnimations,
      ),
      child: CouplePhotoApp(
        albumOverride: seasideAlbum,
        skipIntro: skipIntro,
      ),
    );
  }

  testWidgets('360dp 大字体与 390dp 宽度下首屏完整露出无框巨幅海报、珠宝播放钮与首幕章节眉标', (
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
      await tester.pump(const Duration(milliseconds: 500));

      expect(tester.takeException(), isNull);
      expect(find.text('与你同框'), findsOneWidget);
      expect(find.text('海边那天'), findsOneWidget);

      final playButton = find.bySemanticsLabel('播放回忆');
      expect(playButton, findsOneWidget);
      final playButtonRect = tester.getRect(playButton);
      expect(playButtonRect.bottom, lessThanOrEqualTo(config.size.height));

      final chapterRect = tester.getRect(find.text('01 · 起 · 期待'));
      expect(chapterRect.top, lessThan(config.size.height - 16));
    }
  });

  testWidgets('冷启动开场仪式轻点跳过、画册流与三列网格微胶囊切换正常', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      buildAppWithViewport(size: const Size(390, 844), skipIntro: false),
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('只属于两个人的光影画册'), findsOneWidget);

    await tester.tapAt(const Offset(195, 422));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('只属于两个人的光影画册'), findsNothing);

    expect(find.text('01 · 起 · 期待'), findsOneWidget);
    await tester.tap(find.text('网格'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('01 · 起 · 期待'), findsNothing);

    await tester.tap(find.text('画册'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('01 · 起 · 期待'), findsOneWidget);
  });

  testWidgets('全屏看图：切页、点亮星芒、上滑 3D 掀卡翻面写悄悄话与长按星轨', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(buildAppWithViewport(size: const Size(390, 844)));
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.text('网格'));
    await tester.pump(const Duration(milliseconds: 400));

    final tile2 = find.bySemanticsLabel(RegExp(r'^第 2 张照片'));
    await tester.ensureVisible(tile2);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(tile2, warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);

    expect(find.text('14:48 · 橘子汽水的冰块化得好快'), findsOneWidget);
    expect(find.text('02 / 09'), findsOneWidget);

    // 向左滑切到第 3 张
    await tester.drag(
      find.byType(ExtendedImageGesturePageView),
      const Offset(-320, 0),
    );
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('15:25 · 终于看见海的那一秒'), findsOneWidget);
    expect(find.text('03 / 09'), findsOneWidget);

    // 点亮心动微光（第 3 张初始为 4，点击后变为 5）
    expect(find.bySemanticsLabel('点亮心动微光，当前 4 次'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('点亮心动微光，当前 4 次'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.bySemanticsLabel('点亮心动微光，当前 5 次'), findsOneWidget);

    // 长按触发仙女棒光核（5 -> 6）
    final gesture = await tester.startGesture(const Offset(195, 400));
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.moveBy(const Offset(42, -16));
    await tester.pump(const Duration(milliseconds: 220));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.bySemanticsLabel('点亮心动微光，当前 6 次'), findsOneWidget);

    // 向上推触发物理跟手 3D 掀卡翻面
    await tester.dragFrom(const Offset(195, 560), const Offset(0, -320));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('南湾防波堤长廊'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '今天的海风好温柔');
    await tester.tap(find.text('记下'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('今天的海风好温柔'), findsOneWidget);

    // 翻回正面并返回影集页
    await tester.tap(find.text('翻回正面'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('03 / 09'), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('03 / 09'), findsNothing);
    expect(find.bySemanticsLabel('播放回忆'), findsOneWidget);
  });

  testWidgets('播放回忆双模式剧场：波纹入场 -> 风格切换 -> 暂停继续 -> 拍立得 9 宫收尾与重播', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(buildAppWithViewport(size: const Size(390, 844)));
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.bySemanticsLabel('播放回忆'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('2026.09.19'), findsOneWidget);
    expect(find.text('暖光胶片'), findsOneWidget);
    expect(find.text('液态梦境'), findsOneWidget);
    expect(find.text('复古拍立得'), findsOneWidget);

    // 推进过 1.5s 片头进入第 1 张照片并完成逐字显影
    for (int i = 0; i < 24; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.text('14:12 · 刚上高速就闻到海风了'), findsOneWidget);

    // 切换至「液态梦境」再切换至「复古拍立得」
    await tester.tap(find.text('液态梦境'));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tap(find.text('复古拍立得'));
    await tester.pump(const Duration(milliseconds: 120));

    // 暂停后继续
    await tester.tap(find.byTooltip('暂停'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('已暂停'), findsOneWidget);

    await tester.tap(find.byTooltip('继续'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('已暂停'), findsNothing);

    // 推进播完 9 张进入拍立得 3×3 回忆墙收尾
    for (int i = 0; i < 42; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pump(const Duration(milliseconds: 800));

    expect(find.text('那天一共 9 张，下一次去哪呢'), findsOneWidget);
    expect(find.text('重播'), findsOneWidget);

    await tester.tap(find.text('重播'));
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('2026.09.19'), findsOneWidget);
  });

  testWidgets('减弱动态效果与屏幕外末张退场均无异常', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      buildAppWithViewport(
        size: const Size(360, 640),
        disableAnimations: true,
        skipIntro: false,
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 200));

    await tester.tap(find.text('海边那天'), warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('01 / 09'), findsOneWidget);

    for (int i = 0; i < 8; i++) {
      await tester.drag(
        find.byType(ExtendedImageGesturePageView),
        const Offset(-300, 0),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(find.text('09 / 09'), findsOneWidget);
    expect(find.text('19:20 · 约定好秋天再来一次'), findsOneWidget);

    await tester.tap(find.byTooltip('返回'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(find.bySemanticsLabel('播放回忆'), findsOneWidget);
  });
}
