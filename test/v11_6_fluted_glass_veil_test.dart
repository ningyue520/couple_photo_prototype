import 'dart:async';
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/fluted_glass_veil_background.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

double _contrastRatio(Color a, Color b) {
  final double l1 = a.computeLuminance();
  final double l2 = b.computeLuminance();
  final double bright = l1 > l2 ? l1 : l2;
  final double dark = l1 > l2 ? l2 : l1;
  return (bright + 0.05) / (dark + 0.05);
}

Widget _wrapTestHost({
  required Widget child,
  bool disableAnimations = false,
  bool tickerEnabled = true,
  double textScale = 1.0,
}) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    home: MediaQuery(
      data: MediaQueryData(
        size: const Size(390, 844),
        disableAnimations: disableAnimations,
        textScaler: TextScaler.linear(textScale),
      ),
      child: TickerMode(
        enabled: tickerEnabled,
        child: Scaffold(body: child),
      ),
    ),
  );
}

Future<void> _pumpSteps(WidgetTester tester, int totalMs) async {
  const step = Duration(milliseconds: 40);
  final int count = (totalMs / 40).ceil();
  for (int i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

void main() {
  setUp(() {
    FlutedGlassVeilBackground.resetShaderCacheForTesting();
  });

  group('1. 6 套 GalleryThemePack 低饱和色板与 WCAG AA 对比度守护', () {
    test('全部 6 套主题色板低饱和（绝无刺眼亮蓝）且满足主次文字 WCAG AA 对比度', () {
      for (final GalleryThemePack pack in GalleryThemePack.all) {
        final AdaptivePhotoTheme theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: pack.id,
          ambientTintEnabled: false,
        );
        final FlutedGlassVeilPalette palette = FlutedGlassVeilPalette.fromTheme(
          theme,
        );

        expect(
          palette.isLight,
          !pack.isDark,
          reason: '${pack.label} 明暗模式必须与 GalleryThemePack 一致',
        );
        expect(palette.lightFactor, closeTo(pack.isDark ? 0.0 : 1.0, 0.001));

        // 绝不使用刺眼亮蓝或荧光高饱和色
        final HSLColor seaHsl = HSLColor.fromColor(palette.seaSaltMist);
        final HSLColor amberHsl = HSLColor.fromColor(palette.amberGlow);
        expect(
          seaHsl.saturation,
          lessThanOrEqualTo(0.32),
          reason: '${pack.label} 海盐蓝灰底晕必须保持低饱和，绝不刺眼亮蓝',
        );
        expect(
          amberHsl.saturation,
          lessThanOrEqualTo(0.42),
          reason: '${pack.label} 暖琥珀底晕必须保持低饱和温润克制',
        );

        // WCAG AA 可读性底线验证：主文字 >= 7:1，次文字 >= 4.5:1
        final double primaryContrast = _contrastRatio(
          palette.baseColor,
          pack.textPrimary,
        );
        final double secondaryContrast = _contrastRatio(
          palette.baseColor,
          pack.textSecondary,
        );
        expect(
          primaryContrast,
          greaterThanOrEqualTo(7.0),
          reason: '${pack.label} 主文字对比度应 >= 7.0:1，实际 $primaryContrast',
        );
        expect(
          secondaryContrast,
          greaterThanOrEqualTo(4.5),
          reason: '${pack.label} 次要文字对比度应 >= 4.5:1，实际 $secondaryContrast',
        );
      }

      // 验证连续明暗插值中间态平滑无异常
      final AdaptivePhotoTheme lightTheme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );
      final AdaptivePhotoTheme darkTheme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
        ambientTintEnabled: false,
      );
      final AdaptivePhotoTheme midTheme = AdaptivePhotoTheme.lerp(
        darkTheme,
        lightTheme,
        0.5,
      );
      final FlutedGlassVeilPalette midPalette =
          FlutedGlassVeilPalette.fromTheme(midTheme);
      expect(midPalette.lightFactor, closeTo(0.5, 0.01));
    });

    testWidgets('6 套 GalleryThemePack 逐一挂载渲染零异常', (tester) async {
      for (final GalleryThemePack pack in GalleryThemePack.all) {
        final AdaptivePhotoTheme theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: pack.id,
          ambientTintEnabled: false,
        );
        await tester.pumpWidget(
          _wrapTestHost(
            child: FlutedGlassVeilBackground(
              theme: theme,
              forceFallbackForTest: true,
              child: Center(
                child: Text(
                  '私密暗室 · ${pack.label}',
                  style: TextStyle(color: theme.textPrimary),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byKey(const Key('fluted_glass_veil_surface')), findsOneWidget);
        expect(find.text('私密暗室 · ${pack.label}'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('2. 多级优雅降级：forceFallback / Shader 加载异常 / reduceMotion', () {
    testWidgets(
      '默认 flutter_test 渲染器自动走静态长虹竖纹降级且 pumpAndSettle 瞬间落稳零超时',
      (tester) async {
        final modes = <FlutedGlassVeilRenderMode>[];
        final flowStates = <bool>[];

        await tester.pumpWidget(
          _wrapTestHost(
            child: FlutedGlassVeilBackground(
              theme: AdaptivePhotoTheme.fallbackDark,
              onRenderModeChanged: modes.add,
              onFlowRunningChanged: flowStates.add,
              child: const Center(child: Text('默认测试环境静态降级')),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(modes, isNotEmpty);
        expect(modes.last, FlutedGlassVeilRenderMode.staticFlutedFallback);
        expect(flowStates.every((running) => !running), isTrue);
        expect(find.text('默认测试环境静态降级'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('forceFallbackForTest: true 走极净静态竖纹降级且不阻挡前景交互', (
      tester,
    ) async {
      final modes = <FlutedGlassVeilRenderMode>[];
      final flowStates = <bool>[];
      int tapCount = 0;

      await tester.pumpWidget(
        _wrapTestHost(
          child: FlutedGlassVeilBackground(
            theme: AdaptivePhotoTheme.fallbackDark,
            forceFallbackForTest: true,
            onRenderModeChanged: modes.add,
            onFlowRunningChanged: flowStates.add,
            child: Center(
              child: GestureDetector(
                key: const Key('veil_child_tap_target'),
                onTap: () => tapCount++,
                child: const SizedBox(width: 120, height: 48, child: Text('解锁')),
              ),
            ),
          ),
        ),
      );
      await _pumpSteps(tester, 120);

      expect(modes, isNotEmpty);
      expect(modes.last, FlutedGlassVeilRenderMode.staticFlutedFallback);
      expect(flowStates.every((running) => !running), isTrue);

      await tester.tap(find.byKey(const Key('veil_child_tap_target')));
      await tester.pump();
      expect(tapCount, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('FragmentProgram.fromAsset 加载抛异常时零异常降级并保持静态长虹竖纹', (
      tester,
    ) async {
      final modes = <FlutedGlassVeilRenderMode>[];
      final flowStates = <bool>[];
      int loaderCalls = 0;

      await tester.pumpWidget(
        _wrapTestHost(
          child: FlutedGlassVeilBackground(
            theme: AdaptivePhotoTheme.fallbackLight,
            shaderProgramLoader: (_) async {
              loaderCalls++;
              throw UnsupportedError('Simulated shader unsupported');
            },
            onRenderModeChanged: modes.add,
            onFlowRunningChanged: flowStates.add,
            child: const Center(child: Text('降级可读文本')),
          ),
        ),
      );
      await _pumpSteps(tester, 120);

      expect(loaderCalls, 1);
      expect(modes.last, FlutedGlassVeilRenderMode.staticFlutedFallback);
      expect(flowStates.every((running) => !running), isTrue);
      expect(find.text('降级可读文本'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('reduceMotion (disableAnimations: true) 强制静态无动画且淡散瞬切', (
      tester,
    ) async {
      final modes = <FlutedGlassVeilRenderMode>[];
      final flowStates = <bool>[];
      bool dismissed = false;
      late StateSetter setHostState;

      await tester.pumpWidget(
        _wrapTestHost(
          disableAnimations: true,
          child: StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return FlutedGlassVeilBackground(
                theme: AdaptivePhotoTheme.fallbackDark,
                dismissed: dismissed,
                onRenderModeChanged: modes.add,
                onFlowRunningChanged: flowStates.add,
                child: const Center(child: Text('暗室内容')),
              );
            },
          ),
        ),
      );
      await _pumpSteps(tester, 120);

      expect(modes.last, FlutedGlassVeilRenderMode.reducedMotionStatic);
      expect(flowStates.every((running) => !running), isTrue);
      expect(
        find.descendant(
          of: find.byKey(const Key('fluted_glass_veil_surface')),
          matching: find.byType(CustomPaint),
        ),
        findsOneWidget,
      );

      // reduceMotion 下解锁淡散应瞬时完成，跳过 220ms 过渡
      setHostState(() => dismissed = true);
      await tester.pump();
      expect(
        find.descendant(
          of: find.byKey(const Key('fluted_glass_veil_surface')),
          matching: find.byType(CustomPaint),
        ),
        findsNothing,
      );
      expect(find.text('暗室内容'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('3. Shader 加载、active 停帧、TickerMode/切后台零耗电与 220ms 淡散', () {
    testWidgets(
      '真实 GLSL 着色器加载后响应 active: false / TickerMode / 切后台立即停帧，dismissed: true 220ms 干脆淡散',
      (tester) async {
        final modes = <FlutedGlassVeilRenderMode>[];
        final flowStates = <bool>[];
        bool active = true;
        bool dismissed = false;
        bool tickerEnabled = true;
        late StateSetter setHostState;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return _wrapTestHost(
                tickerEnabled: tickerEnabled,
                child: FlutedGlassVeilBackground(
                  theme: AdaptivePhotoTheme.fallbackDark,
                  active: active,
                  dismissed: dismissed,
                  forceFallbackForTest: false,
                  onRenderModeChanged: modes.add,
                  onFlowRunningChanged: flowStates.add,
                  child: const Center(child: Text('私密暗室前景')),
                ),
              );
            },
          ),
        );
        await _pumpSteps(tester, 160);
        expect(tester.takeException(), isNull);

        final bool shaderActive =
            modes.isNotEmpty &&
            modes.last == FlutedGlassVeilRenderMode.glslFlutedShader;

        // 本仓库 flutter test 环境应成功编译并加载 shaders/fluted_glass_veil.frag
        expect(
          shaderActive,
          isTrue,
          reason:
              'shaders/fluted_glass_veil.frag 必须通过 Impeller/SkSL 编译并进入 glslFlutedShader 模式，实际 modes=$modes',
        );

        // 正常加载 GLSL 时，active: true 应启动流动动画
        expect(flowStates.last, isTrue);

        // 1) active: false 立刻停帧
        setHostState(() => active = false);
        await _pumpSteps(tester, 80);
        expect(flowStates.last, isFalse);

        // 恢复 active: true 应重新流动
        setHostState(() => active = true);
        await _pumpSteps(tester, 80);
        expect(flowStates.last, isTrue);

        // 2) TickerMode(enabled: false)（离屏/路由被覆盖）立刻停帧
        setHostState(() => tickerEnabled = false);
        await _pumpSteps(tester, 80);
        expect(flowStates.last, isFalse);

        setHostState(() => tickerEnabled = true);
        await _pumpSteps(tester, 80);
        expect(flowStates.last, isTrue);

        // 3) 应用生命周期切后台（paused）立刻停帧，回到前台（resumed）恢复
        tester.binding.handleAppLifecycleStateChanged(
          ui.AppLifecycleState.paused,
        );
        await _pumpSteps(tester, 80);
        expect(flowStates.last, isFalse);

        tester.binding.handleAppLifecycleStateChanged(
          ui.AppLifecycleState.resumed,
        );
        await _pumpSteps(tester, 80);
        expect(flowStates.last, isTrue);

        // 4) 解锁成功 dismissed: true -> 立即停帧并在 220ms 内干脆淡散至 0 绘制
        setHostState(() => dismissed = true);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(flowStates.last, isFalse);
        // 100ms 时仍处于 220ms 淡散过渡中
        expect(
          find.descendant(
            of: find.byKey(const Key('fluted_glass_veil_surface')),
            matching: find.byType(CustomPaint),
          ),
          findsOneWidget,
        );

        // 推进至超过 220ms 后完全淡散，底层卸载 CustomPaint 零遮挡，前景保持完好
        await tester.pump(const Duration(milliseconds: 180));
        await tester.pump();
        expect(
          find.descendant(
            of: find.byKey(const Key('fluted_glass_veil_surface')),
            matching: find.byType(CustomPaint),
          ),
          findsNothing,
        );
        expect(find.text('私密暗室前景'), findsOneWidget);

        // 重新上锁 dismissed: false 后恢复长虹锁幕
        setHostState(() => dismissed = false);
        await _pumpSteps(tester, 260);
        expect(
          find.descendant(
            of: find.byKey(const Key('fluted_glass_veil_surface')),
            matching: find.byType(CustomPaint),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('4. 快速连续 mount / dispose 零内存泄漏与异步竞态防护', () {
    testWidgets('快速连续 20 次挂载与卸载（含 Shader 与降级路径）零泄漏零异常', (tester) async {
      for (int i = 0; i < 20; i++) {
        final GalleryThemePack pack =
            GalleryThemePack.all[i % GalleryThemePack.all.length];
        final AdaptivePhotoTheme theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: pack.id,
          ambientTintEnabled: false,
        );
        await tester.pumpWidget(
          _wrapTestHost(
            child: FlutedGlassVeilBackground(
              key: ValueKey<int>(i),
              theme: theme,
              active: i.isEven,
              forceFallbackForTest: i % 3 == 0,
              child: const SizedBox.shrink(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 16));

        // 立即卸载销毁
        await tester.pumpWidget(
          _wrapTestHost(child: const SizedBox.shrink()),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('Shader 异步加载未返回前已 dispose 时，后续回调（成功或异常）均安全丢弃零异常', (
      tester,
    ) async {
      final Completer<ui.FragmentProgram> pendingError =
          Completer<ui.FragmentProgram>();

      await tester.pumpWidget(
        _wrapTestHost(
          child: FlutedGlassVeilBackground(
            theme: AdaptivePhotoTheme.fallbackDark,
            shaderProgramLoader: (_) => pendingError.future,
          ),
        ),
      );
      await tester.pump();

      // 提前销毁组件
      await tester.pumpWidget(_wrapTestHost(child: const SizedBox.shrink()));
      await tester.pump();

      // 异步加载器此时抛错，不应触发 setState after dispose
      pendingError.completeError(StateError('late failure after dispose'));
      await tester.pump(const Duration(milliseconds: 40));
      expect(tester.takeException(), isNull);

      // 另一例：先加载真实程序，组件 dispose 后才延迟完成，同样不能泄漏或抛错
      final ui.FragmentProgram realProgram = await ui.FragmentProgram.fromAsset(
        FlutedGlassVeilBackground.shaderAssetPath,
      );
      final Completer<ui.FragmentProgram> pendingSuccess =
          Completer<ui.FragmentProgram>();
      await tester.pumpWidget(
        _wrapTestHost(
          child: FlutedGlassVeilBackground(
            theme: AdaptivePhotoTheme.fallbackLight,
            shaderProgramLoader: (_) => pendingSuccess.future,
          ),
        ),
      );
      await tester.pump();
      await tester.pumpWidget(_wrapTestHost(child: const SizedBox.shrink()));
      await tester.pump();

      pendingSuccess.complete(realProgram);
      await tester.pump(const Duration(milliseconds: 40));
      expect(tester.takeException(), isNull);
    });
  });

  group('5. 极端窄屏 320×568 @1.5x 与平板横屏 1280×800 零溢出', () {
    testWidgets('320×568 @1.5x 窄屏大字场景下锁幕作为包裹层与 Stack 底层均零溢出', (
      tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(320, 568);

      final AdaptivePhotoTheme darkTheme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              textScaler: TextScaler.linear(1.5),
            ),
            child: Scaffold(
              body: FlutedGlassVeilBackground(
                theme: darkTheme,
                forceFallbackForTest: true,
                child: SafeArea(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          '私密暗室',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: darkTheme.textPrimary,
                            fontSize: 22,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '独立离线加密空间 · 与伴侣同步物理隔离',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: darkTheme.textSecondary,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 60));

      expect(find.byKey(const Key('fluted_glass_veil_surface')), findsOneWidget);
      expect(find.text('私密暗室'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('平板横屏 1280×800（浅色 + 深色）作为 Stack 独立背景层渲染零溢出', (
      tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);

      for (final GalleryThemeId id in const <GalleryThemeId>[
        GalleryThemeId.warmPaper,
        GalleryThemeId.seaSalt,
        GalleryThemeId.eveningCinema,
        GalleryThemeId.graphiteSlate,
      ]) {
        final AdaptivePhotoTheme theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: id,
          ambientTintEnabled: false,
        );
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            home: MediaQuery(
              data: const MediaQueryData(size: Size(1280, 800)),
              child: Scaffold(
                body: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    FlutedGlassVeilBackground(
                      theme: theme,
                      active: false,
                    ),
                    Center(
                      child: Text(
                        '平板暗室门禁 · ${id.label}',
                        style: TextStyle(
                          color: theme.textPrimary,
                          fontSize: 24,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await _pumpSteps(tester, 120);
        expect(
          find.byKey(const Key('fluted_glass_veil_surface')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      }
    });
  });
}
