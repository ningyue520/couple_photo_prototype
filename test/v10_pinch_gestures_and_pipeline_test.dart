import 'dart:async';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/home/home_timeline_view.dart';
import 'package:couple_photo_prototype/pages/home/home_types.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/haptics_service.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_warmup_service.dart';
import 'package:couple_photo_prototype/services/sound_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/detent_pinch_zoom_stage.dart';
import 'package:couple_photo_prototype/widgets/floating_import_progress_pill.dart';
import 'package:couple_photo_prototype/widgets/gallery_modal_sheet.dart';
import 'package:couple_photo_prototype/widgets/gallery_page_route.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/grid_drag_select_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

AdaptivePhotoTheme _testTheme({
  GalleryThemeId id = GalleryThemeId.warmPaper,
}) {
  return AdaptivePhotoTheme.fromGalleryTheme(
    themeId: id,
    ambientTintEnabled: false,
  );
}

AlbumModel _buildSampleAlbum({int count = 24}) {
  final photos = <PhotoItem>[
    for (var i = 0; i < count; i++)
      PhotoItem(
        id: 'v10_p_$i',
        assetPath: 'assets/photos/seaside_0${(i % 4) + 1}.jpg',
        timeLabel: '${(9 + (i % 10)).toString().padLeft(2, '0')}:20',
        caption: '十代光影 #$i',
        aspectHint: i.isEven ? 'portrait' : 'landscape',
        dateLabel:
            '2025.${((i % 4) + 1).toString().padLeft(2, '0')}.${((i % 18) + 1).toString().padLeft(2, '0')}',
        location: i.isEven ? '大理洱海' : '杭州西湖',
        takenAtMs: DateTime(
          2025,
          (i % 4) + 1,
          (i % 18) + 1,
          10,
          i % 60,
        ).millisecondsSinceEpoch,
        focusX: i == 0 ? 0.35 : null,
        focusY: i == 0 ? -0.25 : null,
      ),
  ];
  return AlbumModel(
    albumId: 'alb_v10_pinch',
    title: 'V10 光学测试画册',
    date: '2025.05.20',
    subtitle: '连续段落缩放与手势验证',
    coupleLabel: '林深 · 初夏',
    coverPhotoId: photos.first.id,
    closingLine: '光影常新',
    photos: photos,
  );
}

ImportedPhotoRecord _fakeImportedRecord(int index) {
  return ImportedPhotoRecord(
    path: '/data/user/0/com.withyou/files/user_photos/v10_imp_$index.jpg',
    width: 1200,
    height: 1600,
    aspectHint: 'portrait',
    dateLabel: '2026.12.06',
    timeLabel: '15:30',
    createdAtMs: 1796542200000 + index * 1000,
    operationId: 'op_bg_$index',
    itemIndex: index,
  );
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;

  setUp(() {
    PhotoWarmupService.resetScrollVelocityForTesting();
    PhotoImageProviders.clearProviderCache();
    messenger.setMockMethodCallHandler(
      const MethodChannel('couple_photo_prototype/haptics'),
      (_) async => null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('couple_photo_prototype/sound'),
      (_) async => null,
    );
  });

  tearDown(() {
    GlassToast.dismiss();
    PhotoWarmupService.resetScrollVelocityForTesting();
    messenger.setMockMethodCallHandler(
      const MethodChannel('couple_photo_prototype/haptics'),
      null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('couple_photo_prototype/sound'),
      null,
    );
  });

  group('1. DetentPinchMath 光学变焦环数学物理核', () {
    test('对数指距映射 + 双向迟滞防抖（±0.12 档）+ 非线性橡胶阻尼收敛', () {
      // 双向迟滞：从 1 档内捏推进，0.61 不跳，0.62 精准落槽至 2 档
      expect(
        DetentPinchMath.resolveCommittedIndex(
          currentCommitted: 1,
          continuousIndex: 1.61,
          maxIndex: 4,
        ),
        1,
      );
      expect(
        DetentPinchMath.resolveCommittedIndex(
          currentCommitted: 1,
          continuousIndex: 1.62,
          maxIndex: 4,
        ),
        2,
      );

      // 落槽到 2 档后轻微回抖至 1.50（未跌破 2 - 0.62 = 1.38）不回跳
      expect(
        DetentPinchMath.resolveCommittedIndex(
          currentCommitted: 2,
          continuousIndex: 1.50,
          maxIndex: 4,
        ),
        2,
      );
      // 继续外张至 1.37 精准回落到 1 档
      expect(
        DetentPinchMath.resolveCommittedIndex(
          currentCommitted: 2,
          continuousIndex: 1.37,
          maxIndex: 4,
        ),
        1,
      );

      // 一次直接连续跨越多档（彻底告别单次 _pinchTriggered 死锁）
      expect(
        DetentPinchMath.resolveCommittedIndex(
          currentCommitted: 0,
          continuousIndex: 3.70,
          maxIndex: 4,
        ),
        4,
      );

      // 两端非线性橡胶阻尼严格有界收敛
      final overMax = DetentPinchMath.computeContinuousIndex(
        anchorIndex: 4.0,
        startDistance: 240.0,
        currentDistance: 16.0,
        maxIndex: 4,
      );
      expect(overMax, greaterThan(4.0));
      expect(overMax, lessThanOrEqualTo(4.0 + DetentPinchMath.rubberBandLimit));

      final underMin = DetentPinchMath.computeContinuousIndex(
        anchorIndex: 0.0,
        startDistance: 40.0,
        currentDistance: 360.0,
        maxIndex: 4,
      );
      expect(underMin, lessThan(0.0));
      expect(underMin, greaterThanOrEqualTo(-DetentPinchMath.rubberBandLimit));

      // 真实列宽比映射：向高档推进缩小（<1），跨档后从略大于 1 平滑归 1
      final scaleBeforeSnap = DetentPinchMath.computeVisualScale(
        detents: TimelinePinchDetent.orderedDetents,
        committedIndex: 1,
        continuousIndex: 1.55,
      );
      final scaleAfterSnap = DetentPinchMath.computeVisualScale(
        detents: TimelinePinchDetent.orderedDetents,
        committedIndex: 2,
        continuousIndex: 1.65,
      );
      expect(scaleBeforeSnap, lessThan(1.0));
      expect(scaleAfterSnap, greaterThan(1.0));
    });
  });

  group('2. DetentPinchZoomStage 连续 5 档无死锁、零 rebuild、四阶触感与浮标淡出', () {
    testWidgets(
      '二指触屏与未跨档缩放全过程严格 0 次 child rebuild，Transform 全程常驻且滚动即时锁死',
      (tester) async {
        final theme = _testTheme();
        var childBuilds = 0;
        var active = 1; // 3列
        final controller = DetentPinchZoomController<int>(
          detents: const <PinchZoomDetent<int>>[
            PinchZoomDetent<int>(value: 0, label: '2列', visualColumns: 2.0),
            PinchZoomDetent<int>(value: 1, label: '3列', visualColumns: 3.0),
            PinchZoomDetent<int>(value: 2, label: '4列', visualColumns: 4.0),
          ],
          initialIndex: active,
        );
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 390,
                height: 600,
                child: DetentPinchZoomStage<int>(
                  theme: theme,
                  controller: controller,
                  detents: const <PinchZoomDetent<int>>[
                    PinchZoomDetent<int>(
                      value: 0,
                      label: '2列',
                      visualColumns: 2.0,
                    ),
                    PinchZoomDetent<int>(
                      value: 1,
                      label: '3列',
                      visualColumns: 3.0,
                    ),
                    PinchZoomDetent<int>(
                      value: 2,
                      label: '4列',
                      visualColumns: 4.0,
                    ),
                  ],
                  activeValue: active,
                  onDetentChanged: (next) => active = next,
                  builder: (context, scrollLock, _) {
                    childBuilds++;
                    return ListView.builder(
                      physics: LockableBouncingScrollPhysics(
                        lockedListenable: scrollLock,
                        parent: const AlwaysScrollableScrollPhysics(),
                      ),
                      itemCount: 30,
                      itemBuilder: (_, i) => SizedBox(
                        height: 60,
                        child: Text('row_$i'),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );

        expect(childBuilds, 1);
        // 常驻 Transform 节点在静止态即已挂载
        expect(
          find.descendant(
            of: find.byType(DetentPinchZoomStage<int>),
            matching: find.byType(Transform),
          ),
          findsWidgets,
        );

        // 两指按下瞬间零 rebuild 且立刻锁死滚屏
        final p1 = await tester.startGesture(const Offset(110, 300), pointer: 1);
        final p2 = await tester.startGesture(const Offset(280, 300), pointer: 2);
        await tester.pump();
        expect(controller.isScrollLocked, isTrue);
        expect(childBuilds, 1, reason: '二指触屏瞬间不得触发 child rebuild');
        expect(find.byKey(const Key('detent_pinch_dial_overlay')), findsOneWidget);

        // 连续微幅捏合多帧（未跨档）：严格 0 次 child rebuild
        for (var step = 1; step <= 4; step++) {
          await p1.moveBy(const Offset(2, 0));
          await p2.moveBy(const Offset(-2, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(childBuilds, 1, reason: '连续捏合未跨档期间必须严格 0 次 rebuild');
        expect(controller.progress.visualScale, lessThan(1.0));

        // 松手由 SpringSimulation 弹性回位，仍保持 0 次 child rebuild
        await p1.up();
        await p2.up();
        await tester.pump();
        expect(controller.isScrollLocked, isFalse);

        // 等待弹簧回位 + 550ms 延迟 + 220ms 淡出完成
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 300));
        expect(childBuilds, 1);
        expect(find.byKey(const Key('detent_pinch_dial_overlay')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '不松手一口气连续跨越 5 档（2列→3列→4列→月→年再一路返回 2列）并精准按序触发四阶触感与微声效',
      (tester) async {
        final theme = _testTheme();
        var current = TimelinePinchDetent.day2;
        final transitions = <TimelinePinchDetent>[];
        final hapticLog = <HapticCue>[];
        final soundLog = <AppSoundEffect>[];
        var virtualClockMs = 1000;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) {
                  return SizedBox(
                    width: 390,
                    height: 640,
                    child: DetentPinchZoomStage<TimelinePinchDetent>(
                      theme: theme,
                      detents: TimelinePinchDetent.orderedDetents,
                      activeValue: current,
                      soundEnabled: true,
                      clockMs: () => virtualClockMs,
                      onHapticCue: hapticLog.add,
                      onSoundEffect: soundLog.add,
                      onDetentChanged: (next) {
                        transitions.add(next);
                        setState(() => current = next);
                      },
                      builder: (_, _, _) => Center(child: Text(current.label)),
                    ),
                  );
                },
              ),
            ),
          ),
        );

        // 两指宽距 300px 起手（位于 2列）
        final p1 = await tester.startGesture(const Offset(45, 320), pointer: 11);
        final p2 = await tester.startGesture(const Offset(345, 320), pointer: 12);
        await tester.pump();

        // 渐进内捏（每步推进 60ms，让四阶触感清晰呈现 preDetentTension -> detentSnap）
        const innerDistances = <double>[
          278, 260, 248, 232, 222, 210, 192, 174, 156, 138, 120,
          104, 88, 74, 60, 48, 36, 26, 20,
        ];
        for (final d in innerDistances) {
          virtualClockMs += 60;
          final half = d * 0.5;
          await p1.moveTo(Offset(195 - half, 320));
          await p2.moveTo(Offset(195 + half, 320));
          await tester.pump(const Duration(milliseconds: 16));
        }

        // 确认一路不松手跨越了 3列 -> 4列 -> 月 -> 年，并触发极限柔撞 boundaryThud
        expect(current, TimelinePinchDetent.year);
        expect(
          transitions,
          containsAllInOrder(<TimelinePinchDetent>[
            TimelinePinchDetent.day3,
            TimelinePinchDetent.day4,
            TimelinePinchDetent.month,
            TimelinePinchDetent.year,
          ]),
        );
        expect(hapticLog, contains(HapticCue.preDetentTension));
        expect(hapticLog, contains(HapticCue.detentSnap));
        expect(hapticLog, contains(HapticCue.boundaryThud));
        expect(soundLog, contains(AppSoundEffect.detentClick));
        // 首次 preDetentTension 必须在首次 detentSnap 之前触发
        expect(
          hapticLog.indexOf(HapticCue.preDetentTension),
          lessThan(hapticLog.indexOf(HapticCue.detentSnap)),
        );

        // 依然不松手，反向外张一路回到 2列 并继续过拉触发最小档 boundaryThud
        const outerDistances = <double>[
          36, 52, 72, 96, 126, 158, 194, 234, 276, 316, 354, 380,
        ];
        for (final d in outerDistances) {
          virtualClockMs += 60;
          final half = d * 0.5;
          await p1.moveTo(Offset(195 - half, 320));
          await p2.moveTo(Offset(195 + half, 320));
          await tester.pump(const Duration(milliseconds: 16));
        }

        expect(current, TimelinePinchDetent.day2);
        expect(
          transitions.where((d) => d == TimelinePinchDetent.day2).length,
          greaterThanOrEqualTo(1),
        );

        // 松手由弹簧平滑回位并清理 550ms 浮标定时器
        await p1.up();
        await p2.up();
        await tester.pumpAndSettle(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 900));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('42ms 连跨防黏连棘轮与 soundEnabled:false 静音开关精准生效', (
      tester,
    ) async {
      final theme = _testTheme();
      var current = TimelinePinchDetent.day2;
      final hapticLog = <HapticCue>[];
      final soundLog = <AppSoundEffect>[];
      var virtualClockMs = 5000;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return SizedBox(
                  width: 390,
                  height: 600,
                  child: DetentPinchZoomStage<TimelinePinchDetent>(
                    theme: theme,
                    detents: TimelinePinchDetent.orderedDetents,
                    activeValue: current,
                    soundEnabled: false,
                    clockMs: () => virtualClockMs,
                    onHapticCue: hapticLog.add,
                    onSoundEffect: soundLog.add,
                    onDetentChanged: (next) => setState(() => current = next),
                    builder: (_, _, _) => Center(child: Text(current.label)),
                  ),
                );
              },
            ),
          ),
        ),
      );

      final p1 = await tester.startGesture(const Offset(40, 300), pointer: 21);
      final p2 = await tester.startGesture(const Offset(350, 300), pointer: 22);
      await tester.pump();

      // 极速 10ms 内连跨两档（< 42ms 冷却窗）→ 只响 1 次 detentSnap 防马达黏连
      virtualClockMs += 5;
      await p1.moveTo(const Offset(105, 300));
      await p2.moveTo(const Offset(285, 300));
      await tester.pump();

      virtualClockMs += 10;
      await p1.moveTo(const Offset(145, 300));
      await p2.moveTo(const Offset(245, 300));
      await tester.pump();

      expect(
        hapticLog.where((c) => c == HapticCue.detentSnap).length,
        1,
        reason: '42ms 防黏连棘轮应合并极速连跨震动',
      );
      expect(soundLog, isEmpty, reason: 'soundEnabled:false 时不得播放微音效');

      await p1.up();
      await p2.up();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 900));
    });

    testWidgets('单指按住或双指缩放中途切 enabled:false 零 markNeedsBuild 异常且安全释放锁', (
      tester,
    ) async {
      final theme = _testTheme();
      final controller = DetentPinchZoomController<TimelinePinchDetent>(
        detents: TimelinePinchDetent.orderedDetents,
        initialIndex: 1,
      );
      addTearDown(controller.dispose);
      var enabled = true;
      late StateSetter outerSetState;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                outerSetState = setState;
                return Column(
                  children: <Widget>[
                    // 模拟顶栏监听同一个共享 controller
                    ValueListenableBuilder<PinchZoomProgress<TimelinePinchDetent>>(
                      valueListenable: controller.progressListenable,
                      builder: (_, p, _) => Text('z=${p.committedIndex}'),
                    ),
                    Expanded(
                      child: DetentPinchZoomStage<TimelinePinchDetent>(
                        theme: theme,
                        controller: controller,
                        detents: TimelinePinchDetent.orderedDetents,
                        activeValue: TimelinePinchDetent.day3,
                        enabled: enabled,
                        onDetentChanged: (_) {},
                        builder: (_, _, _) => const SizedBox.expand(),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );

      // 场景 A：单指按住期间（模拟长按进入多选态）切 enabled=false -> 零异常
      final single = await tester.startGesture(const Offset(180, 320), pointer: 71);
      await tester.pump();
      outerSetState(() => enabled = false);
      await tester.pump();
      await single.up();
      await tester.pump();
      expect(tester.takeException(), isNull);

      // 场景 B：恢复 enabled=true，双指捏合中途强切 enabled=false -> post-frame 安全复位且零异常
      outerSetState(() => enabled = true);
      await tester.pump();
      final g1 = await tester.startGesture(const Offset(100, 320), pointer: 72);
      final g2 = await tester.startGesture(const Offset(280, 320), pointer: 73);
      await tester.pump();
      expect(controller.isScrollLocked, isTrue);

      outerSetState(() => enabled = false);
      await tester.pump();
      await tester.pump();
      expect(controller.isScrollLocked, isFalse);
      await g1.up();
      await g2.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('3 指介入后抬起 1 指以剩余两指无缝重锚，下一帧严格零跳档且可继续流畅跨档', (
      tester,
    ) async {
      final theme = _testTheme();
      var current = TimelinePinchDetent.day3;
      final transitions = <TimelinePinchDetent>[];
      final controller = DetentPinchZoomController<TimelinePinchDetent>(
        detents: TimelinePinchDetent.orderedDetents,
        initialIndex: current.index,
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return SizedBox(
                  width: 390,
                  height: 600,
                  child: DetentPinchZoomStage<TimelinePinchDetent>(
                    theme: theme,
                    controller: controller,
                    detents: TimelinePinchDetent.orderedDetents,
                    activeValue: current,
                    onDetentChanged: (next) {
                      transitions.add(next);
                      setState(() => current = next);
                    },
                    builder: (_, _, _) => Center(child: Text(current.label)),
                  ),
                );
              },
            ),
          ),
        ),
      );

      // 1) 双指初始距 240px 起手（位于 3列），轻微内捏至约 215px（未跨档，continuousIndex > 1.0）
      final p1 = await tester.startGesture(const Offset(75, 300), pointer: 81);
      final p2 = await tester.startGesture(const Offset(315, 300), pointer: 82);
      await tester.pump();
      await p1.moveTo(const Offset(88, 300));
      await p2.moveTo(const Offset(302, 300));
      await tester.pump(const Duration(milliseconds: 16));

      final double indexBeforeThirdFinger = controller.progress.continuousIndex;
      expect(indexBeforeThirdFinger, greaterThan(1.05));
      expect(indexBeforeThirdFinger, lessThan(1.55));
      expect(current, TimelinePinchDetent.day3);
      expect(transitions, isEmpty);

      // 2) 第 3 根手指落在靠近 p1 仅 60px 处（若不重锚，抬起 p2 后距离从 240 骤降至 60 会疯狂跳 3 档！）
      final p3 = await tester.startGesture(const Offset(148, 300), pointer: 83);
      await tester.pump();
      // 抬起原来的 p2，剩余 p1(88, 300) 与 p3(148, 300)，距离 60px
      await p2.up();
      await tester.pump();

      // 3) 剩余两指仅微动 2px：无缝重锚后 continuousIndex 几乎零跳变，严禁跳档！
      await p3.moveBy(const Offset(-2, 0));
      await tester.pump(const Duration(milliseconds: 16));
      final double indexAfterReanchor = controller.progress.continuousIndex;
      expect(
        (indexAfterReanchor - indexBeforeThirdFinger).abs(),
        lessThan(0.08),
        reason: '3指抬1指后必须以剩余两指距离无缝重锚，严禁突跳',
      );
      expect(current, TimelinePinchDetent.day3);
      expect(transitions, isEmpty);

      // 4) 用剩余两指继续顺滑内捏（从 58px 捏至 36px），应自然平滑跨入 4列
      await p1.moveTo(const Offset(99, 300));
      await p3.moveTo(const Offset(135, 300));
      await tester.pump(const Duration(milliseconds: 16));
      expect(current, TimelinePinchDetent.day4);
      expect(transitions, <TimelinePinchDetent>[TimelinePinchDetent.day4]);

      await p1.up();
      await p3.up();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 900));
      expect(tester.takeException(), isNull);
    });
  });

  group('3. HomeTimelineView V10 集成：人脸锚点、速度上报与滑动连选', () {
    testWidgets('HomeTimelineView 渲染人脸锚点 alignment、支持双指跨档与多选滑动连选', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final interactionStore = MemoryInteractionStore(useDetailedStorage: false);
      addTearDown(interactionStore.dispose);
      final album = _buildSampleAlbum(count: 18);
      final entries = album.photos
          .map((p) => LibraryPhotoEntry(album: album, photo: p))
          .toList(growable: false);
      final hidden = ValueNotifier<String?>(null);
      addTearDown(hidden.dispose);

      var cols = 3;
      var selecting = false;
      final selected = <String>{};
      TimelineZoomLevel zoom = TimelineZoomLevel.day;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return HomeTimelineView(
                  theme: _testTheme(),
                  interactionStore: interactionStore,
                  filteredEntries: entries,
                  entriesForFilter: (_) => entries,
                  gridColumns: cols,
                  timelineFilter: TimelineFilter.all,
                  isSelecting: selecting,
                  selectedCompositeKeys: Set<String>.unmodifiable(selected),
                  hiddenSourcePhotoId: hidden,
                  safeBottom: 0,
                  compositeKeyFor: (e) => '${e.album.albumId}::${e.photo.id}',
                  onGridColumnsChanged: (c) => setState(() => cols = c),
                  onToggleSelecting: () => setState(() => selecting = !selecting),
                  onFilterChanged: (_) {},
                  onEmptyActionTap: () {},
                  onToggleSelectEntry: (k, cur) => setState(() {
                    if (cur) {
                      selected.remove(k);
                    } else {
                      selected.add(k);
                    }
                  }),
                  onStartSelectEntry: (k) => setState(() {
                    selecting = true;
                    selected.add(k);
                  }),
                  onZoomLevelChanged: (z) => setState(() => zoom = z),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) 首张照片带 focusX=0.35, focusY=-0.25，应正确透传为 GalleryPhotoCard.imageAlignment
      final firstCard = tester.widget<GalleryPhotoCard>(
        find.byType(GalleryPhotoCard).first,
      );
      expect(firstCard.imageAlignment, const Alignment(0.35, -0.25));

      // 2) 在时间线舞台直接双指外张从 3列 -> 2列
      final stageCenter = tester.getCenter(
        find.byKey(const Key('timeline_detent_pinch_stage')),
      );
      final g1 = await tester.startGesture(
        stageCenter + const Offset(-45, 0),
        pointer: 31,
      );
      final g2 = await tester.startGesture(
        stageCenter + const Offset(45, 0),
        pointer: 32,
      );
      await tester.pump();
      await g1.moveTo(stageCenter + const Offset(-120, 0));
      await g2.moveTo(stageCenter + const Offset(120, 0));
      await tester.pump();
      expect(cols, 2);
      expect(zoom, TimelineZoomLevel.day);
      await g1.up();
      await g2.up();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 900));

      // 3) 进入多选模式后，横向拖拽扫过第一排 2 张照片触发滑动连选
      await tester.tap(find.text('选择'));
      await tester.pumpAndSettle();
      expect(selecting, isTrue);

      final cards = find.byType(GalleryPhotoCard);
      final rect0 = tester.getRect(cards.at(0));
      final rect1 = tester.getRect(cards.at(1));
      final drag = await tester.startGesture(rect0.center, pointer: 33);
      await drag.moveTo(rect0.center + const Offset(22, 0));
      await tester.pump();
      await drag.moveTo(rect1.center);
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();

      expect(selected.length, greaterThanOrEqualTo(2));
      expect(tester.takeException(), isNull);
    });
  });

  group('4. GridDragSelectController 滑动连选、反选还原与边缘自动滚屏', () {
    test('正向连选、往回拖动精确还原、二次拖拽反选与逐格微震计数', () {
      var haptics = 0;
      final ctrl = GridDragSelectController(
        hapticCooldownMs: 0,
        onStepHaptic: () => haptics++,
      );
      addTearDown(ctrl.dispose);

      final keys = List<String>.generate(10, (i) => 'k_$i');
      final selected = <String>{'k_1'};

      // 从未选中的 k_2 拖到 k_5 再往回退到 k_3：最终应新增 k_2, k_3，而 k_4, k_5 恢复未选，k_1 保持原态
      ctrl.simulateDragForTesting(
        fromIndex: 2,
        pathIndices: const <int>[3, 4, 5, 4, 3],
        orderedKeys: keys,
        isSelected: selected.contains,
        onApplySelection: (k, v) => v ? selected.add(k) : selected.remove(k),
      );
      expect(selected, <String>{'k_1', 'k_2', 'k_3'});
      expect(haptics, 6);

      // 从已选中的 k_1 拖到 k_3：反选模式，清空 k_1..k_3
      ctrl.simulateDragForTesting(
        fromIndex: 1,
        pathIndices: const <int>[2, 3],
        orderedKeys: keys,
        isSelected: selected.contains,
        onApplySelection: (k, v) => v ? selected.add(k) : selected.remove(k),
      );
      expect(selected, isEmpty);
    });

    testWidgets('拖入底部 72dp 热区自动变速向下滚屏并连续勾选新入屏项', (tester) async {
      final scrollCtrl = ScrollController();
      final dragCtrl = GridDragSelectController(hapticCooldownMs: 0);
      addTearDown(() {
        scrollCtrl.dispose();
        dragCtrl.dispose();
      });

      final keys = List<String>.generate(48, (i) => 'tile_$i');
      final selected = <String>{};

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return SizedBox(
                  width: 360,
                  height: 500,
                  child: GridDragSelectRegion(
                    controller: dragCtrl,
                    enabled: true,
                    scrollController: scrollCtrl,
                    orderedItemKeys: keys,
                    isSelected: selected.contains,
                    onApplySelection: (k, v) => setState(() {
                      if (v) {
                        selected.add(k);
                      } else {
                        selected.remove(k);
                      }
                    }),
                    child: GridView.builder(
                      controller: scrollCtrl,
                      physics: LockableBouncingScrollPhysics(
                        lockedListenable: dragCtrl.isDraggingListenable,
                        parent: const AlwaysScrollableScrollPhysics(),
                      ),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                          ),
                      itemCount: keys.length,
                      itemBuilder: (context, index) {
                        return GridDragSelectItem(
                          controller: dragCtrl,
                          itemKey: keys[index],
                          index: index,
                          child: Container(
                            key: Key('grid_item_$index'),
                            color: selected.contains(keys[index])
                                ? Colors.amber
                                : Colors.grey,
                          ),
                        );
                      },
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );

      final item0 = tester.getCenter(find.byKey(const Key('grid_item_0')));
      final g = await tester.startGesture(item0, pointer: 41);
      // 横向起滑激活连选
      await g.moveTo(item0 + const Offset(28, 0));
      await tester.pump();
      expect(dragCtrl.isDragging, isTrue);

      // 拖入底部 72dp 边缘热区（容器高 500，y = 482 深度触发自动滚屏）
      await g.moveTo(const Offset(240, 482));
      for (var frame = 0; frame < 14; frame++) {
        await tester.pump(const Duration(milliseconds: 24));
      }
      expect(scrollCtrl.offset, greaterThan(20.0));
      expect(selected.length, greaterThanOrEqualTo(6));

      await g.up();
      await tester.pumpAndSettle();
      expect(dragCtrl.isDragging, isFalse);
    });
  });

  group('5. GalleryPageRoute 二代可中断左边缘跟手滑返 + 标准弹层 + 二代 GlassToast', () {
    testWidgets('左边缘拖拽不足回弹、半途打断并拉超阈值成功返回上一页', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  key: const Key('open_second'),
                  onPressed: () {
                    Navigator.of(context).push<void>(
                      GalleryPageRoute<void>(
                        builder: (_) => const Scaffold(
                          body: Center(child: Text('二级画廊页')),
                        ),
                      ),
                    );
                  },
                  child: const Text('首页'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_second')));
      await tester.pumpAndSettle();
      expect(find.text('二级画廊页'), findsOneWidget);

      // 1) 左边缘右拖 60px (< 35% * 400 = 140) 后松手 -> 弹簧回正留在本页
      final gShort = await tester.startGesture(const Offset(10, 400), pointer: 51);
      await gShort.moveBy(const Offset(60, 0));
      await tester.pump();
      await gShort.up();
      await tester.pumpAndSettle();
      expect(find.text('二级画廊页'), findsOneWidget);

      // 2) 左边缘右拖 70px 松手开始回弹 -> 32ms 后半途打断重新接管并拖超 220px -> 弹出返回首页
      final gInterrupt = await tester.startGesture(
        const Offset(10, 400),
        pointer: 52,
      );
      await gInterrupt.moveBy(const Offset(70, 0));
      await tester.pump();
      await gInterrupt.up();
      await tester.pump(const Duration(milliseconds: 32));

      final gCatch = await tester.startGesture(
        const Offset(90, 400),
        pointer: 53,
      );
      await gCatch.moveBy(const Offset(190, 0));
      await tester.pump();
      await gCatch.up();
      await tester.pumpAndSettle();
      expect(find.text('二级画廊页'), findsNothing);
      expect(find.text('首页'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('GalleryModalSheet / KeyboardAwareSheetWrapper / GalleryEmptyState 渲染正常', (
      tester,
    ) async {
      final theme = _testTheme();
      var actionTapped = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: <Widget>[
                  TextButton(
                    key: const Key('open_modal_sheet'),
                    onPressed: () {
                      showGalleryModalSheet<void>(
                        context: context,
                        theme: theme,
                        title: '写一句悄悄话',
                        subtitle: '只留在彼此能看见的相纸背面',
                        builder: (_) => KeyboardAwareSheetWrapper(
                          theme: theme,
                          maxLength: 60,
                          currentLength: 54,
                          counterHint: '轻点空白可收起键盘',
                          child: const Text('表单内容'),
                        ),
                      );
                    },
                    child: const Text('打开弹层'),
                  ),
                  Expanded(
                    child: GalleryEmptyState(
                      theme: theme,
                      illustration: GalleryEmptyIllustration.capsuleSeal,
                      title: '还没有封存时光胶囊',
                      subtitle: '写一封寄给明年的信',
                      actionLabel: '写一封胶囊',
                      actionKey: const Key('empty_action_btn'),
                      onAction: () => actionTapped = true,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      final btnSize = tester.getSize(find.byKey(const Key('empty_action_btn')));
      expect(btnSize.height, greaterThanOrEqualTo(48.0));
      await tester.tap(find.byKey(const Key('empty_action_btn')));
      expect(actionTapped, isTrue);

      await tester.tap(find.byKey(const Key('open_modal_sheet')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('gallery_modal_sheet_handle')), findsOneWidget);
      expect(find.text('写一句悄悄话'), findsOneWidget);
      expect(find.text('54/60'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('二代 GlassToast 支持撤销按钮、自定义 Key、1.5px 细进度条与向上轻扫消隐', (
      tester,
    ) async {
      final theme = _testTheme();
      var undoCalls = 0;

      late BuildContext hostCtx;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                hostCtx = context;
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      );

      // 1) 带「撤销」按钮与自定义 Key
      GlassToast.show(
        hostCtx,
        '已移至回收站',
        theme: theme,
        icon: Icons.delete_outline_rounded,
        actionLabel: '撤销',
        onAction: () => undoCalls++,
        toastKey: const Key('trash_undo_snackbar'),
        actionKey: const Key('trash_undo_action_btn'),
      );
      await tester.pump(const Duration(milliseconds: 260));
      expect(find.byKey(const Key('trash_undo_snackbar')), findsOneWidget);
      expect(find.byKey(const Key('trash_undo_action_btn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('trash_undo_action_btn')));
      await tester.pumpAndSettle();
      expect(undoCalls, 1);
      expect(find.byKey(const Key('trash_undo_snackbar')), findsNothing);

      // 2) 向上轻扫立即消隐且零 Timer 泄漏
      GlassToast.show(
        hostCtx,
        '向上轻扫可立即消隐',
        theme: theme,
        duration: const Duration(seconds: 4),
        allowSwipeDismiss: true,
        toastKey: const Key('swipe_toast'),
      );
      await tester.pump(const Duration(milliseconds: 260));
      expect(find.byKey(const Key('swipe_toast')), findsOneWidget);

      await tester.fling(
        find.byKey(const Key('swipe_toast')),
        const Offset(0, -60),
        600,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('swipe_toast')), findsNothing);

      // 3) 普通纯轻提示默认透传指针（绝不遮挡 320dp 窄屏顶栏按钮）
      var topBtnTapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                hostCtx = context;
                return Align(
                  alignment: Alignment.topCenter,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: TextButton(
                      key: const Key('top_bar_action_under_toast'),
                      onPressed: () => topBtnTapped = true,
                      child: const Text('顶栏按钮'),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );
      GlassToast.show(
        hostCtx,
        '已恢复照片至原相册',
        theme: theme,
        toastKey: const Key('passive_toast'),
      );
      await tester.pump(const Duration(milliseconds: 240));
      expect(find.byKey(const Key('passive_toast')), findsOneWidget);
      await tester.tap(find.byKey(const Key('top_bar_action_under_toast')));
      expect(topBtnTapped, isTrue);
      GlassToast.dismiss();
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('6. 标准解码桶、速度感知预热、后台导入队列与拟音资源校验', () {
    test('microGrid 共享离散解码桶 2列/3列/4列 100% 命中同一标准 Provider', () {
      expect(PhotoImageProviders.microGridBucketWidth(300, 1.0), 240);
      expect(PhotoImageProviders.microGridBucketWidth(390, 2.0), 360);
      expect(PhotoImageProviders.microGridBucketWidth(390, 3.0), 480);
      expect(PhotoImageProviders.microGridBucketWidth(3000, 4.0), 480);

      const path = 'assets/photos/seaside_01.jpg';
      final p2 = PhotoImageProviders.sharedGridTile(
        path,
        logicalScreenWidth: 390,
        devicePixelRatio: 3.0,
      );
      final p3 = PhotoImageProviders.sharedGridTile(
        path,
        logicalScreenWidth: 390,
        devicePixelRatio: 3.0,
      );
      final p4 = PhotoImageProviders.stillForTier(
        path,
        tier: PhotoDecodeTier.microGrid,
        logicalScreenWidth: 390,
        devicePixelRatio: 3.0,
      );
      expect(identical(p2, p3), isTrue);
      expect(identical(p2, p4), isTrue);
    });

    test('PhotoWarmupService 速度分级感知（含迟滞防抖）与三级内存压力优雅降载', () {
      final cache = PaintingBinding.instance.imageCache;
      final prevMax = cache.maximumSize;
      final prevBytes = cache.maximumSizeBytes;
      addTearDown(() {
        cache.maximumSize = prevMax;
        cache.maximumSizeBytes = prevBytes;
      });

      PhotoWarmupService.configureImageCache();
      expect(PhotoWarmupService.currentScrollVelocityTier, ScrollVelocityTier.idle);

      PhotoWarmupService.reportScrollVelocity(600);
      expect(
        PhotoWarmupService.currentScrollVelocityTier,
        ScrollVelocityTier.smooth,
      );

      PhotoWarmupService.reportScrollVelocity(2600);
      expect(
        PhotoWarmupService.currentScrollVelocityTier,
        ScrollVelocityTier.fastFling,
      );

      // 迟滞区（1700 仍高于 1500 退出门槛）保持 fastFling
      PhotoWarmupService.reportScrollVelocity(1700);
      expect(
        PhotoWarmupService.currentScrollVelocityTier,
        ScrollVelocityTier.fastFling,
      );

      // 减速回 smooth -> 停止回 idle
      PhotoWarmupService.reportScrollVelocity(800);
      expect(
        PhotoWarmupService.currentScrollVelocityTier,
        ScrollVelocityTier.smooth,
      );
      PhotoWarmupService.reportScrollVelocity(0);
      expect(PhotoWarmupService.currentScrollVelocityTier, ScrollVelocityTier.idle);

      // 三级内存降载逐步收紧缓存上限
      PhotoWarmupService.handleMemoryPressure(MemoryPressureLevel.moderate);
      expect(cache.maximumSize, 90);
      PhotoWarmupService.handleMemoryPressure(MemoryPressureLevel.runningLow);
      expect(cache.maximumSize, 48);
      PhotoWarmupService.handleMemoryPressure(MemoryPressureLevel.critical);
      expect(cache.maximumSizeBytes, 56 << 20);
    });

    testWidgets('BackgroundImportCoordinator 分批落库、取消中止与 FloatingImportProgressPill 联动', (
      tester,
    ) async {
      final chunkGate = Completer<void>();
      var batchCallCount = 0;
      final committedCounts = <int>[];
      BackgroundImportSummary? finishedSummary;

      final coordinator = BackgroundImportCoordinator.forTesting(
        completedDisplayDuration: const Duration(milliseconds: 300),
        acknowledgeImporter: (_) async => true,
        batchImporter: (uris, {required spaceSaver, required maxCount}) async {
          batchCallCount++;
          if (batchCallCount == 2) {
            await chunkGate.future;
          }
          final records = List<ImportedPhotoRecord>.generate(
            uris.length,
            (i) => _fakeImportedRecord(batchCallCount * 10 + i),
          );
          return MediaImportResult(
            operationId: 'op_chunk_$batchCallCount',
            status: MediaImportStatus.success,
            photos: records,
            failureCount: 0,
          );
        },
      );
      addTearDown(coordinator.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: <Widget>[
                FloatingImportProgressPill(
                  theme: _testTheme(),
                  coordinator: coordinator,
                ),
              ],
            ),
          ),
        ),
      );

      // 空闲态胶囊不挂载
      expect(
        find.byKey(const Key('floating_import_progress_pill')),
        findsNothing,
      );

      // 提交 5 张 URI，分片大小 2（分 3 批：2 + 2 + 1）
      coordinator.enqueueUriImport(
        uris: const <String>['u1', 'u2', 'u3', 'u4', 'u5'],
        targetAlbumId: 'alb_1',
        targetAlbumTitle: '海风相册',
        chunkSize: 2,
        onBatchImported: (_, records) => committedCounts.add(records.length),
        onCompleted: (summary) => finishedSummary = summary,
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // 第一批（2张）应已立刻落库渐显，胶囊展示正在收入 2/5
      expect(committedCounts, <int>[2]);
      expect(
        find.byKey(const Key('floating_import_progress_pill')),
        findsOneWidget,
      );
      expect(find.textContaining('2/5'), findsOneWidget);

      // 点击胶囊上的「取消」按钮中断第 3 批
      await tester.tap(find.byKey(const Key('floating_import_cancel_btn')));
      await tester.pump();
      chunkGate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(finishedSummary, isNotNull);
      expect(finishedSummary!.cancelled, isTrue);
      expect(finishedSummary!.succeededCount, 4);
      expect(batchCallCount, 2, reason: '取消后第 3 批不得继续执行');

      // 300ms 自动退场后胶囊消失
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('floating_import_progress_pill')),
        findsNothing,
      );
    });

    test('新增 4 个 Foley 拟音 OGG 文件合法存在且总增量严格 < 120KB', () {
      const files = <String>[
        'assets/audio/sfx_detent_click.ogg',
        'assets/audio/sfx_paper_flip.ogg',
        'assets/audio/sfx_wax_crack.ogg',
        'assets/audio/sfx_brass_stamp.ogg',
      ];
      var totalBytes = 0;
      for (final rel in files) {
        final f = File(rel);
        expect(f.existsSync(), isTrue, reason: '$rel 必须存在');
        final bytes = f.readAsBytesSync();
        expect(bytes.length, greaterThan(500));
        // Ogg 容器魔数 OggS
        expect(
          String.fromCharCodes(bytes.take(4)),
          'OggS',
          reason: '$rel 必须为合法 Ogg 容器',
        );
        totalBytes += bytes.length;
      }
      expect(totalBytes, lessThan(120 * 1024));
      // 验证 4 个新枚举 wireName 完整对应
      expect(AppSoundEffect.detentClick.wireName, 'detent_click');
      expect(AppSoundEffect.paperFlip.wireName, 'paper_flip');
      expect(AppSoundEffect.waxCrack.wireName, 'wax_crack');
      expect(AppSoundEffect.brassStamp.wireName, 'brass_stamp');
    });
  });
}
