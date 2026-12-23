import 'dart:io';
import 'dart:math' as math;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/haptics_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sound_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/detent_pinch_zoom_stage.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

AdaptivePhotoTheme _stage4Theme() => AdaptivePhotoTheme.fromGalleryTheme(
  themeId: GalleryThemeId.warmPaper,
  ambientTintEnabled: false,
);

const List<PinchZoomDetent<int>> _phoneDetents = <PinchZoomDetent<int>>[
  PinchZoomDetent<int>(value: 2, label: '2列', visualColumns: 2.0),
  PinchZoomDetent<int>(value: 3, label: '3列', visualColumns: 3.0),
  PinchZoomDetent<int>(value: 4, label: '4列', visualColumns: 4.0),
];

const List<PinchZoomDetent<int>> _tabletLandDetents = <PinchZoomDetent<int>>[
  PinchZoomDetent<int>(value: 4, label: '4列', visualColumns: 4.0),
  PinchZoomDetent<int>(value: 5, label: '5列', visualColumns: 5.0),
  PinchZoomDetent<int>(value: 6, label: '6列', visualColumns: 6.0),
];

double _solveDistance({
  required double targetZ,
  required double anchorIndex,
  double startDistance = 180.0,
  double referenceSpanPx = 180.0,
  int maxIndex = 2,
}) {
  var lo = 16.0;
  var hi = 460.0;
  for (var i = 0; i < 28; i++) {
    final mid = (lo + hi) * 0.5;
    final z = DetentPinchMath.computeContinuousIndex(
      anchorIndex: anchorIndex,
      startDistance: startDistance,
      currentDistance: mid,
      maxIndex: maxIndex,
      referenceSpanPx: referenceSpanPx,
    );
    if (z > targetZ) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return lo;
}

Future<({
  AlbumLibraryStore library,
  MemoryInteractionStore interactions,
  ScrollController scrollController,
  AlbumModel album,
})> _pumpAlbumGrid(
  WidgetTester tester, {
  Size size = const Size(392, 800),
  bool chapterByDay = false,
  int photoCount = 120,
  bool disableAnimations = false,
  double scrollFraction = 0.45,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);

  final library = AlbumLibraryStore();
  final interactions = MemoryInteractionStore();
  addTearDown(library.dispose);
  addTearDown(interactions.dispose);

  final path = (await tester.runAsync(() async {
    final dir = await Directory.systemTemp.createTemp('album_pinch_s4_');
    addTearDown(() => dir.delete(recursive: true));
    return writeTempTestPhoto(dir);
  }))!;

  final album = AlbumModel(
    albumId: 'pinch_s4',
    title: 'Stage4 Album',
    date: '2026.12.03',
    subtitle: '',
    coupleLabel: 'A & B',
    coverPhotoId: 'p0',
    closingLine: '',
    chapterByDayEnabled: chapterByDay,
    photos: List<PhotoItem>.generate(
      photoCount,
      (i) => PhotoItem(
        id: 'p$i',
        assetPath: path,
        timeLabel: '12:00',
        caption: '',
        dateLabel: '2026.12.0${1 + (i ~/ 25)}',
        aspectHint: 'portrait',
      ),
    ),
  );
  await tester.runAsync(() => library.load(initialSeedAlbum: album));

  Widget app = MaterialApp(
    home: AlbumPage(
      albumId: album.albumId,
      libraryStore: library,
      interactionStore: interactions,
    ),
  );
  if (disableAnimations) {
    app = MediaQuery(
      data: MediaQueryData(
        size: size,
        devicePixelRatio: 1.0,
        disableAnimations: true,
      ),
      child: app,
    );
  }
  await tester.pumpWidget(app);
  await tester.pump();
  await tester.tap(find.text('网格').first);
  await tester.pumpAndSettle();

  final scrollController = tester
      .widgetList<CustomScrollView>(find.byType(CustomScrollView))
      .firstWhere(
        (v) =>
            v.controller?.hasClients == true &&
            v.controller!.position.maxScrollExtent > 200,
      )
      .controller!;
  if (scrollFraction > 0) {
    scrollController.jumpTo(
      scrollController.position.maxScrollExtent * scrollFraction,
    );
    await tester.pumpAndSettle();
  }
  return (
    library: library,
    interactions: interactions,
    scrollController: scrollController,
    album: album,
  );
}

int _gridColumns(WidgetTester tester) {
  final grid = tester.widget<SliverGrid>(find.bySubtype<SliverGrid>().first);
  return (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
      .crossAxisCount;
}

Rect _cardRect(WidgetTester tester, String photoId) {
  return tester.getRect(
    find.byWidgetPredicate(
      (w) => w is GalleryPhotoCard && w.photo.id == photoId,
    ),
  );
}

String _pickCenterCardId(
  WidgetTester tester, {
  int? modulo,
  int? remainder,
}) {
  final stageCenter = tester.getCenter(find.byType(DetentPinchZoomStage<int>));
  String? bestId;
  var bestDist = double.infinity;
  for (final card in tester.widgetList<GalleryPhotoCard>(
    find.byType(GalleryPhotoCard),
  )) {
    final idx = int.parse(card.photo.id.substring(1));
    if (modulo != null && remainder != null && idx % modulo != remainder) {
      continue;
    }
    final dist = (_cardRect(tester, card.photo.id).center - stageCenter)
        .distance;
    if (dist < bestDist) {
      bestDist = dist;
      bestId = card.photo.id;
    }
  }
  return bestId!;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;

  setUp(() {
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
    messenger.setMockMethodCallHandler(
      const MethodChannel('couple_photo_prototype/haptics'),
      null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('couple_photo_prototype/sound'),
      null,
    );
  });

  group('P0-1: Direct tracking, reversal symmetry and pan continuity', () {
    test('shifted-log mapping removes start deadzone and reversal pit', () {
      for (final span in <double>[180.0, 360.0]) {
        double zAt(double d) => DetentPinchMath.computeContinuousIndex(
          anchorIndex: 1.0,
          startDistance: 180.0,
          currentDistance: d,
          maxIndex: 2,
          referenceSpanPx: span,
        );
        final startGain = (zAt(190.0) - zAt(180.0)).abs();
        final midGain = (zAt(240.0) - zAt(230.0)).abs();
        final reverseGain = (zAt(180.0) - zAt(190.0)).abs();
        // 起步响应不得低于中段（彻底消除旧版 0.32 起步死区）
        expect(startGain, greaterThan(midGain));
        // 严格路径无关与对称反向
        expect((reverseGain - startGain).abs(), lessThan(1e-9));
        // 在起手距离附近穿越无粘滞坑
        final nearStartGain = (zAt(185.0) - zAt(175.0)).abs();
        expect(nearStartGain, greaterThan(midGain));
      }
    });

    testWidgets(
      'panning focal center while zooming follows positively and never jumps across detent threshold',
      (tester) async {
        await _pumpAlbumGrid(tester, size: const Size(392, 800));
        final focalId = _pickCenterCardId(tester, modulo: 3, remainder: 1);
        final startCenter = _cardRect(tester, focalId).center;

        final p1 = await tester.startGesture(
          startCenter - const Offset(90, 0),
          pointer: 1,
        );
        final p2 = await tester.startGesture(
          startCenter + const Offset(90, 0),
          pointer: 2,
        );
        await tester.pump();

        final dBefore = _solveDistance(targetZ: 0.3802, anchorIndex: 1.0);
        final dAfter = _solveDistance(targetZ: 0.3798, anchorIndex: 1.0);
        final shifted = startCenter + const Offset(40, 18);

        await p1.moveTo(shifted - Offset(dBefore / 2, 0));
        await p2.moveTo(shifted + Offset(dBefore / 2, 0));
        await tester.pump(const Duration(milliseconds: 16));
        expect(_gridColumns(tester), 3);
        final beforePos = _cardRect(tester, focalId).center;
        // 向右下方平移时，焦点照片必须正向跟随，严禁反向倒退
        expect(beforePos.dx - startCenter.dx, greaterThan(15.0));
        expect(beforePos.dy - startCenter.dy, greaterThan(8.0));

        await p1.moveTo(shifted - Offset(dAfter / 2, 0));
        await p2.moveTo(shifted + Offset(dAfter / 2, 0));
        await tester.pump(const Duration(milliseconds: 16));
        expect(_gridColumns(tester), 2);
        final afterPos = _cardRect(tester, focalId).center;
        // 跨档瞬间焦点跳变严格 < 1px（修改前为 18.19px）
        expect((afterPos - beforePos).distance, lessThan(1.0));

        await p1.up();
        await p2.up();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 900));
      },
    );
  });

  group('P0-2: Velocity-aware release and critically damped settle', () {
    test('release decision respects slow precision, fast flick and bias', () {
      // 慢速停在 1.44 保持当前 3 列
      expect(
        DetentPinchMath.resolveReleaseTargetIndex(
          committedIndex: 1,
          continuousIndex: 1.44,
          velocityDetentsPerSec: 0.0,
          maxIndex: 2,
          preferCommittedBias: true,
        ),
        1,
      );
      // 快速向 4 列甩捏在 1.32 顺势完成到 4 列
      expect(
        DetentPinchMath.resolveReleaseTargetIndex(
          committedIndex: 1,
          continuousIndex: 1.32,
          velocityDetentsPerSec: 3.0,
          maxIndex: 2,
          preferCommittedBias: true,
        ),
        2,
      );
      // 已切到 4 列后轻微松弛回退到 1.48（慢速）不意外弹回 3 列
      expect(
        DetentPinchMath.resolveReleaseTargetIndex(
          committedIndex: 2,
          continuousIndex: 1.48,
          velocityDetentsPerSec: 0.0,
          maxIndex: 2,
          preferCommittedBias: true,
        ),
        2,
      );
      // 犹豫反向拉回带负速度时不误切到 4 列
      expect(
        DetentPinchMath.resolveReleaseTargetIndex(
          committedIndex: 1,
          continuousIndex: 1.49,
          velocityDetentsPerSec: -1.6,
          maxIndex: 2,
          preferCommittedBias: true,
        ),
        1,
      );
    });

    testWidgets(
      'pause before lift decays stale velocity, critically damped settle has zero secondary bounce and anchors focal alignment',
      (tester) async {
        final ctrl = DetentPinchZoomController<int>(
          detents: _phoneDetents,
          initialIndex: 1,
        );
        addTearDown(ctrl.dispose);
        var active = 3;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) => SizedBox(
                  width: 392,
                  height: 800,
                  child: DetentPinchZoomStage<int>(
                    theme: _stage4Theme(),
                    controller: ctrl,
                    detents: _phoneDetents,
                    activeValue: active,
                    gridLayout: (
                      spacing: 8,
                      horizontalInsets: 32,
                      maxWidth: double.infinity,
                    ),
                    onDetentChanged: (v) => setState(() => active = v),
                    builder: (_, _, _) => const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ),
        );

        // 在非中心位置快速推到 ~1.44，然后停顿 140ms 再松手
        const focusCenter = Offset(120, 260);
        final dMid = _solveDistance(
          targetZ: 1.24,
          anchorIndex: 1.0,
          startDistance: 220.0,
        );
        final dPause = _solveDistance(
          targetZ: 1.44,
          anchorIndex: 1.0,
          startDistance: 220.0,
        );
        final p1 = await tester.startGesture(
          focusCenter - const Offset(110, 0),
          pointer: 10,
        );
        final p2 = await tester.startGesture(
          focusCenter + const Offset(110, 0),
          pointer: 11,
        );
        await tester.pump(const Duration(milliseconds: 16));
        await p1.moveTo(
          focusCenter - Offset(dMid / 2, 0),
          timeStamp: const Duration(milliseconds: 16),
        );
        await p2.moveTo(
          focusCenter + Offset(dMid / 2, 0),
          timeStamp: const Duration(milliseconds: 16),
        );
        await tester.pump(const Duration(milliseconds: 16));
        await p1.moveTo(
          focusCenter - Offset(dPause / 2, 0),
          timeStamp: const Duration(milliseconds: 32),
        );
        await p2.moveTo(
          focusCenter + Offset(dPause / 2, 0),
          timeStamp: const Duration(milliseconds: 32),
        );
        await tester.pump(const Duration(milliseconds: 16));
        final zBeforePause = ctrl.progress.continuousIndex;
        expect(zBeforePause, greaterThan(1.30));
        expect(zBeforePause, lessThan(1.52));
        final focalAtPinch = ctrl.progress.focalAlignment;

        // 停顿 140ms 后松手：陈旧速度已衰减为 0，应稳稳留在 3 列
        await tester.pump(const Duration(milliseconds: 140));
        await p1.up(timeStamp: const Duration(milliseconds: 172));
        await p2.up(timeStamp: const Duration(milliseconds: 172));
        await tester.pump();
        expect(active, 3, reason: '停稳后抬手不得被 140ms 前的陈旧速度误切档');

        // 采样归位全程：严格单调收敛、零二次回弹、归位期间 focalAlignment 不甩尾漂移
        var prevZ = ctrl.progress.continuousIndex;
        var minZ = prevZ;
        for (var i = 0; i < 36; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          final p = ctrl.progress;
          if (p.isSettling) {
            expect(p.focalAlignment, focalAtPinch);
          }
          expect(p.continuousIndex, lessThanOrEqualTo(prevZ + 0.0005));
          prevZ = p.continuousIndex;
          minZ = math.min(minZ, p.continuousIndex);
        }
        expect(minZ, greaterThanOrEqualTo(0.999), reason: '临界阻尼归位不得过冲二次回弹');
        await tester.pump(const Duration(milliseconds: 900));
      },
    );
  });

  group('P0-3: Focal-row blank elimination without breaking order or focus', () {
    for (final cfg in <({String name, Size size, bool chapter})>[
      (name: 'phone portrait plain', size: const Size(392, 800), chapter: false),
      (name: 'phone landscape plain', size: const Size(800, 392), chapter: false),
      (name: 'tablet portrait chapter', size: const Size(800, 1100), chapter: true),
      (name: 'tablet landscape plain', size: const Size(1200, 800), chapter: false),
    ]) {
      testWidgets(
        '${cfg.name}: holding at zoomed-in density fills focal row completely in original order with <1px threshold continuity',
        (tester) async {
          await _pumpAlbumGrid(
            tester,
            size: cfg.size,
            chapterByDay: cfg.chapter,
          );
          final startCols = _gridColumns(tester);
          final minCols = cfg.size.width < 600
              ? 2
              : (cfg.size.width == 1200 ? 4 : 3);
          final startIndex = (startCols - minCols).toDouble();
          final span = cfg.size.shortestSide >= 600 ? 360.0 : 180.0;
          // 手机竖屏从 3->2 放大，平板竖屏默认即最小 3 列，先测 3->4 再反向 4->3
          final int dir = startCols > minCols ? -1 : 1;
          final int targetCols = startCols + dir;

          final focalId = _pickCenterCardId(tester);
          final focalIdx = int.parse(focalId.substring(1));
          final startCenter = _cardRect(tester, focalId).center;

          final a = await tester.startGesture(
            startCenter - const Offset(90, 0),
            pointer: 20,
          );
          final b = await tester.startGesture(
            startCenter + const Offset(90, 0),
            pointer: 21,
          );
          await tester.pump();

          Future<void> moveToZ(double targetZ) async {
            final d = _solveDistance(
              targetZ: targetZ,
              anchorIndex: startIndex,
              referenceSpanPx: span,
            );
            await a.moveTo(startCenter - Offset(d / 2, 0));
            await b.moveTo(startCenter + Offset(d / 2, 0));
            await tester.pump(const Duration(milliseconds: 16));
          }

          // 1) 临界点跨档瞬间：焦点误差严格 < 1px
          final edge = startIndex + dir * 0.62;
          await moveToZ(edge - dir * 0.0001);
          expect(_gridColumns(tester), startCols);
          final beforeFocus = _cardRect(tester, focalId).center;

          await moveToZ(edge + dir * 0.0001);
          expect(_gridColumns(tester), targetCols);
          final afterFocus = _cardRect(tester, focalId).center;
          expect((afterFocus - beforeFocus).distance, lessThan(1.0));

          // 2) 继续推进到目标原生列数并保持不松手
          await moveToZ((targetCols - minCols).toDouble());
          await tester.pump(const Duration(milliseconds: 220));

          // 检查焦点所在行：原始顺序严格递增、无留白、无重复、无变形
          final rowInGroup = cfg.chapter ? (focalIdx % 25) : focalIdx;
          final groupBase = cfg.chapter ? (focalIdx ~/ 25) * 25 : 0;
          final rowStartIdx = groupBase + (rowInGroup ~/ targetCols) * targetCols;
          final rowRects = <Rect>[
            for (var c = 0; c < targetCols; c++)
              _cardRect(tester, 'p${rowStartIdx + c}'),
          ];
          for (var c = 1; c < rowRects.length; c++) {
            expect(
              rowRects[c - 1].right,
              lessThan(rowRects[c].left),
              reason: '焦点行照片必须严格保持原始从左到右顺序',
            );
            expect(
              rowRects[c].width,
              closeTo(rowRects[0].width, 0.5),
              reason: '照片宽度一致，无拉伸变形',
            );
          }
          // 对比相邻完整行的左右边界，焦点行零留白！
          final refRowStart = rowStartIdx >= groupBase + targetCols
              ? rowStartIdx - targetCols
              : rowStartIdx + targetCols;
          final refLeft = _cardRect(tester, 'p$refRowStart').left;
          final refRight =
              _cardRect(tester, 'p${refRowStart + targetCols - 1}').right;
          expect(
            (rowRects.first.left - refLeft).abs(),
            lessThan(1.0),
            reason: '保持在目标列数时焦点行左侧不得出现留白',
          );
          expect(
            (rowRects.last.right - refRight).abs(),
            lessThan(1.0),
            reason: '保持在目标列数时焦点行右侧不得出现留白',
          );

          // 3) 不松手反向捏回原列数：反向跨档瞬间焦点误差依然 < 1px
          final reverseEdge = edge - dir * 0.24;
          await moveToZ(reverseEdge + dir * 0.0001);
          expect(_gridColumns(tester), targetCols);
          final beforeRev = _cardRect(tester, focalId).center;
          await moveToZ(reverseEdge - dir * 0.0001);
          expect(_gridColumns(tester), startCols);
          final afterRev = _cardRect(tester, focalId).center;
          expect((afterRev - beforeRev).distance, lessThan(1.0));

          await a.up();
          await b.up();
          await tester.pumpAndSettle();
          await tester.pump(const Duration(milliseconds: 900));
        },
      );
    }
  });

  group('P0-4: Continuous gestures, interruptions, re-grab and edge regions', () {
    testWidgets(
      're-grabbing settling photo 50ms after release and crossing back preserves focal photo without jump or viewer tap',
      (tester) async {
        await _pumpAlbumGrid(tester, size: const Size(392, 800));
        final focalId = _pickCenterCardId(tester, modulo: 3, remainder: 1);
        final startCenter = _cardRect(tester, focalId).center;

        // 1) 从 3 列放大到 2 列半途 (z=0.20) 立刻松手，让 _rowSettle 处于半归位动画状态
        final g1 = await tester.startGesture(
          startCenter - const Offset(90, 0),
          pointer: 30,
        );
        final g2 = await tester.startGesture(
          startCenter + const Offset(90, 0),
          pointer: 31,
        );
        await tester.pump();
        final dPartial2 = _solveDistance(targetZ: 0.20, anchorIndex: 1.0);
        await g1.moveTo(startCenter - Offset(dPartial2 / 2, 0));
        await g2.moveTo(startCenter + Offset(dPartial2 / 2, 0));
        await tester.pump(const Duration(milliseconds: 16));
        expect(_gridColumns(tester), 2);
        await g1.up();
        await g2.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // 2) 50ms 半归位状态下重新捏住同一张照片并立刻捏合跨回 3 列
        final heldCenter = _cardRect(tester, focalId).center;
        final r1 = await tester.startGesture(
          heldCenter - const Offset(90, 0),
          pointer: 32,
        );
        final r2 = await tester.startGesture(
          heldCenter + const Offset(90, 0),
          pointer: 33,
        );
        await tester.pump();
        expect(
          (_cardRect(tester, focalId).center - heldCenter).distance,
          lessThan(1.0),
          reason: '半归位重捏接管瞬间不得跳变',
        );

        // 连续逐步捏合跨回 3 列，并在跨档临界瞬间检查连续性（不得跳飞）
        final stage = tester.widget<DetentPinchZoomStage<int>>(
          find.byType(DetentPinchZoomStage<int>),
        );
        expect(stage.activeValue, 2);
        var prevPos = _cardRect(tester, focalId).center;
        var crossedTo3 = false;
        double crossJump = 0.0;
        for (var dist = 176.0; dist >= 100.0; dist -= 4.0) {
          final prevCols = _gridColumns(tester);
          await r1.moveTo(heldCenter - Offset(dist / 2, 0));
          await r2.moveTo(heldCenter + Offset(dist / 2, 0));
          await tester.pump(const Duration(milliseconds: 16));
          final nowPos = _cardRect(tester, focalId).center;
          if (prevCols == 2 && _gridColumns(tester) == 3) {
            crossedTo3 = true;
            crossJump = (nowPos - prevPos).distance;
            break;
          }
          prevPos = nowPos;
        }
        expect(crossedTo3, isTrue);
        // 焦点照片必须在屏幕内且跨档瞬时位移极小（修改前直接飞丢 55 张图到 p102..p119）
        expect(crossJump, lessThan(2.5));
        expect(
          (_cardRect(tester, focalId).center.dy - heldCenter.dy).abs(),
          lessThan(2.0),
        );

        await r1.cancel();
        await r2.up();
        await tester.pumpAndSettle();
        // 确认未误开大图也未误进入多选态
        expect(find.byType(DetentPinchZoomStage<int>), findsOneWidget);
        expect(find.text('已选'), findsNothing);
        await tester.pump(const Duration(milliseconds: 900));
      },
    );

    testWidgets(
      'single-gesture multi-detent sweep (2->3->4->3->2), 3-to-2 reanchor, 1-finger hold scroll lock, and top/bottom regions',
      (tester) async {
        final env = await _pumpAlbumGrid(
          tester,
          size: const Size(392, 800),
          scrollFraction: 0.45,
        );
        final sc = env.scrollController;

        // A) 同一次手势连跨多档（3->2->3->4->3）+ 3指误触抬1指无缝重锚
        final focalId = _pickCenterCardId(tester, modulo: 3, remainder: 1);
        final c = _cardRect(tester, focalId).center;
        final p1 = await tester.startGesture(c - const Offset(90, 0), pointer: 40);
        final p2 = await tester.startGesture(c + const Offset(90, 0), pointer: 41);
        await tester.pump();

        for (final step in <(double, int)>[
          (0.0, 2),
          (1.0, 3),
          (2.0, 4),
          (1.0, 3),
        ]) {
          final d = _solveDistance(targetZ: step.$1, anchorIndex: 1.0);
          await p1.moveTo(c - Offset(d / 2, 0));
          await p2.moveTo(c + Offset(d / 2, 0));
          await tester.pump(const Duration(milliseconds: 16));
          expect(_gridColumns(tester), step.$2);
          // 焦点始终在可视区内且 Y 锚定稳定
          expect((_cardRect(tester, focalId).center.dy - c.dy).abs(), lessThan(4.0));
        }

        // 3 指误触落在偏离位置，然后抬起 p2 剩 p1 + p3 重锚：下一帧不得跳变
        final before3rd = _cardRect(tester, focalId).center;
        final p3 = await tester.startGesture(c + const Offset(20, 45), pointer: 42);
        await tester.pump();
        await p2.up();
        await tester.pump();
        await p3.moveBy(const Offset(1, 0));
        await tester.pump(const Duration(milliseconds: 16));
        expect((_cardRect(tester, focalId).center - before3rd).distance, lessThan(2.0));

        // 提前抬起 p3，p1 仍按住直到归位结束，然后才抬起 p1 并验证立即单指滚动
        await p3.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await p1.up();
        await tester.pumpAndSettle();

        final beforeScroll = sc.offset;
        await tester.drag(
          find.byType(DetentPinchZoomStage<int>),
          const Offset(0, -100),
        );
        await tester.pumpAndSettle();
        expect(sc.offset, greaterThan(beforeScroll));

        // B) 画册顶部与底部缩放均在合法滚动边界内无异常
        for (final edgeOffset in <double>[
          sc.position.minScrollExtent,
          sc.position.maxScrollExtent,
        ]) {
          sc.jumpTo(edgeOffset);
          await tester.pumpAndSettle();
          final edgeFocal = _pickCenterCardId(tester);
          final ec = _cardRect(tester, edgeFocal).center;
          final e1 = await tester.startGesture(
            ec - const Offset(80, 0),
            pointer: 50,
          );
          final e2 = await tester.startGesture(
            ec + const Offset(80, 0),
            pointer: 51,
          );
          await tester.pump();
          await e1.moveTo(ec - const Offset(135, 0));
          await e2.moveTo(ec + const Offset(135, 0));
          await tester.pump(const Duration(milliseconds: 16));
          expect(sc.offset, greaterThanOrEqualTo(sc.position.minScrollExtent - 0.1));
          expect(sc.offset, lessThanOrEqualTo(sc.position.maxScrollExtent + 0.1));
          await e1.up();
          await e2.up();
          await tester.pumpAndSettle();
        }
        await tester.pump(const Duration(milliseconds: 900));
      },
    );

    testWidgets(
      'scroll lock stays active while 1 finger remains down after 2-to-1 release until last finger lifts',
      (tester) async {
        final ctrl = DetentPinchZoomController<int>(
          detents: _phoneDetents,
          initialIndex: 1,
        );
        addTearDown(ctrl.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 392,
                height: 800,
                child: DetentPinchZoomStage<int>(
                  theme: _stage4Theme(),
                  controller: ctrl,
                  detents: _phoneDetents,
                  activeValue: 3,
                  gridLayout: (
                    spacing: 8,
                    horizontalInsets: 32,
                    maxWidth: double.infinity,
                  ),
                  onDetentChanged: (_) {},
                  builder: (_, _, _) => const SizedBox.expand(),
                ),
              ),
            ),
          ),
        );

        final p1 = await tester.startGesture(const Offset(100, 400), pointer: 60);
        final p2 = await tester.startGesture(const Offset(290, 400), pointer: 61);
        await tester.pump(const Duration(milliseconds: 16));
        await p1.moveBy(const Offset(-25, 0));
        await p2.moveBy(const Offset(25, 0));
        await tester.pump(const Duration(milliseconds: 16));

        // 抬起第 2 指，第 1 指保持按压直到归位结束
        await p2.up();
        await tester.pump();
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(ctrl.isScrollLocked, isTrue, reason: '剩余手指未离开前不得提前解锁滚屏');

        await p1.up();
        await tester.pump();
        expect(ctrl.isScrollLocked, isFalse, reason: '全部手指抬起后必须立即解锁滚屏');
        await tester.pump(const Duration(milliseconds: 900));
      },
    );

    testWidgets(
      'rapid 6-cycle pinch stress leaves zero exceptions, zero dial/scroll-lock residue and preserves tap/scroll',
      (tester) async {
        final env = await _pumpAlbumGrid(
          tester,
          size: const Size(392, 800),
          chapterByDay: true,
        );
        final sc = env.scrollController;
        final stageFinder = find.byType(DetentPinchZoomStage<int>);
        final stageCenter = tester.getCenter(stageFinder);

        for (var round = 0; round < 6; round++) {
          final pA = await tester.startGesture(
            stageCenter - const Offset(85, 0),
            pointer: 100 + round * 2,
          );
          final pB = await tester.startGesture(
            stageCenter + const Offset(85, 0),
            pointer: 101 + round * 2,
          );
          await tester.pump(const Duration(milliseconds: 16));
          final double targetHalf = round.isEven ? 145.0 : 42.0;
          await pA.moveTo(stageCenter - Offset(targetHalf, 0));
          await pB.moveTo(stageCenter + Offset(targetHalf, 0));
          await tester.pump(const Duration(milliseconds: 16));
          // 偶发模拟动画中途反向或取消
          if (round % 3 == 2) {
            await pA.cancel();
            await pB.up();
          } else {
            await pA.up();
            await pB.up();
          }
          await tester.pump(const Duration(milliseconds: 40));
        }

        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 650));
        await tester.pump(const Duration(milliseconds: 300));

        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('detent_pinch_dial_overlay')), findsNothing);
        expect(find.text('已选'), findsNothing);
        final beforeDrag = sc.offset;
        await tester.drag(stageFinder, const Offset(0, -120));
        await tester.pumpAndSettle();
        expect(sc.offset, greaterThan(beforeDrag));
      },
    );
  });

  group('P1-1, P1-2, P1-3: Boundary damping, haptics/sound and dial polish', () {
    test('album boundary damping is restrained, monotonic and consistent across phone/tablet', () {
      // 最小档继续放大：递增但增速递减，极限 <= 1.056
      final sMin1 = DetentPinchMath.computeVisualScale(
        detents: _phoneDetents,
        committedIndex: 0,
        continuousIndex: -0.10,
        gridWidth: 360,
        spacing: 8,
      );
      final sMin2 = DetentPinchMath.computeVisualScale(
        detents: _phoneDetents,
        committedIndex: 0,
        continuousIndex: -DetentPinchMath.rubberBandLimit,
        gridWidth: 360,
        spacing: 8,
      );
      expect(sMin1, greaterThan(1.0));
      expect(sMin2, greaterThan(sMin1));
      expect(sMin2, closeTo(1.055, 0.002));

      // 最大档继续缩小：手机 4 列与平板横屏 6 列极限均克制在 >= 0.955（零大面积背景暴露）
      final phoneMaxOut = DetentPinchMath.computeVisualScale(
        detents: _phoneDetents,
        committedIndex: 2,
        continuousIndex: 2.0 + DetentPinchMath.rubberBandLimit,
        gridWidth: 360,
        spacing: 8,
      );
      final tabletMaxOut = DetentPinchMath.computeVisualScale(
        detents: _tabletLandDetents,
        committedIndex: 2,
        continuousIndex: 2.0 + DetentPinchMath.rubberBandLimit,
        gridWidth: 1172,
        spacing: 8,
      );
      expect(phoneMaxOut, closeTo(0.955, 0.002));
      expect(tabletMaxOut, closeTo(0.955, 0.002));

      // 验证 rubberBand 越接近极限，额外增幅越小
      final step1 = DetentPinchMath.rubberBand(0.2) - DetentPinchMath.rubberBand(0.0);
      final step2 = DetentPinchMath.rubberBand(0.4) - DetentPinchMath.rubberBand(0.2);
      final step3 = DetentPinchMath.rubberBand(0.6) - DetentPinchMath.rubberBand(0.4);
      expect(step2, lessThan(step1));
      expect(step3, lessThan(step2));
    });

    testWidgets(
      'album haptics omit preDetentTension, suppress rapid threshold oscillation and distinguish boundaryThud without click sound',
      (tester) async {
        final haptics = <HapticCue>[];
        final sounds = <AppSoundEffect>[];
        var clockMs = 1000;
        var active = 3;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) => SizedBox(
                  width: 392,
                  height: 800,
                  child: DetentPinchZoomStage<int>(
                    theme: _stage4Theme(),
                    detents: _phoneDetents,
                    activeValue: active,
                    soundEnabled: true,
                    snapHapticCooldownMs: 72,
                    clockMs: () => clockMs,
                    gridLayout: (
                      spacing: 8,
                      horizontalInsets: 32,
                      maxWidth: double.infinity,
                    ),
                    onHapticCue: haptics.add,
                    onSoundEffect: sounds.add,
                    onDetentChanged: (v) => setState(() => active = v),
                    builder: (_, _, _) => const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ),
        );

        final p1 = await tester.startGesture(const Offset(106, 400), pointer: 70);
        final p2 = await tester.startGesture(const Offset(286, 400), pointer: 71);
        await tester.pump();

        Future<void> moveTo(double z, int dtMs) async {
          clockMs += dtMs;
          final d = _solveDistance(targetZ: z, anchorIndex: 1.0);
          await p1.moveTo(Offset(196 - d / 2, 400));
          await p2.moveTo(Offset(196 + d / 2, 400));
          await tester.pump(const Duration(milliseconds: 16));
        }

        // 推到未跨档区间 1.54：不得触发 preDetentTension
        await moveTo(1.54, 40);
        expect(haptics, isEmpty);
        expect(sounds, isEmpty);

        // 真正跨到 4 列 (1.66)：触发 1 次 detentSnap + 1 次 detentClick
        await moveTo(1.66, 40);
        expect(active, 4);
        expect(haptics, <HapticCue>[HapticCue.detentSnap]);
        expect(sounds, <AppSoundEffect>[AppSoundEffect.detentClick]);

        // 80ms 内快速反向跨回 3 列（< 120ms 反向防高频连振窗）：不重复振动
        await moveTo(1.34, 80);
        expect(active, 3);
        expect(haptics.length, 1);

        // 充分间隔后跨入 4 列并顶到极限边界：触发 boundaryThud 但不额外播 detentClick
        await moveTo(1.70, 200);
        final clicksBeforeBoundary = sounds.length;
        await moveTo(2.28, 120);
        expect(haptics.last, HapticCue.boundaryThud);
        expect(sounds.length, clicksBeforeBoundary);

        // 在边界附近微晃（2.28 -> 2.10 -> 2.28 未退过重武装阈值 2.03）：不得重复震动
        final thudsBefore =
            haptics.where((c) => c == HapticCue.boundaryThud).length;
        await moveTo(2.10, 60);
        await moveTo(2.28, 60);
        expect(
          haptics.where((c) => c == HapticCue.boundaryThud).length,
          thudsBefore,
        );

        await p1.up();
        await p2.up();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 900));
      },
    );

    testWidgets(
      'optical dial avoids occluding top-row focal photo and honours reduced motion',
      (tester) async {
        // 1) 普通模式：顶部第 1 行缩放，浮标自动移至底部，与顶部焦点照片重叠面积 = 0
        final env = await _pumpAlbumGrid(
          tester,
          size: const Size(392, 800),
          scrollFraction: 0.0,
        );
        env.scrollController.jumpTo(360);
        await tester.pumpAndSettle();

        final topCard = _cardRect(tester, 'p1');
        final t1 = await tester.startGesture(
          topCard.center - const Offset(60, 0),
          pointer: 80,
        );
        final t2 = await tester.startGesture(
          topCard.center + const Offset(60, 0),
          pointer: 81,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        final dialFinder = find.byKey(const Key('detent_pinch_dial_overlay'));
        expect(dialFinder, findsOneWidget);
        final dialRect = tester.getRect(dialFinder);
        final inter = dialRect.intersect(topCard);
        final overlapArea =
            inter.width > 0 && inter.height > 0 ? inter.width * inter.height : 0.0;
        expect(overlapArea, 0.0, reason: '顶部焦点缩放时列数浮标必须避让，零遮挡焦点照片');
        expect(dialRect.top, greaterThan(400.0));

        await t1.up();
        await t2.up();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 300));
        expect(dialFinder, findsNothing);

        // 2) 减少动态效果模式：跨档无报错、列数与浮标同步、松手即稳态
        await _pumpAlbumGrid(
          tester,
          size: const Size(392, 800),
          disableAnimations: true,
        );
        final focalId = _pickCenterCardId(tester);
        final c = _cardRect(tester, focalId).center;
        final r1 = await tester.startGesture(c - const Offset(90, 0), pointer: 82);
        final r2 = await tester.startGesture(c + const Offset(90, 0), pointer: 83);
        await tester.pump();
        final d2 = _solveDistance(targetZ: 0.0, anchorIndex: 1.0);
        await r1.moveTo(c - Offset(d2 / 2, 0));
        await r2.moveTo(c + Offset(d2 / 2, 0));
        await tester.pump();
        expect(_gridColumns(tester), 2);
        await r1.up();
        await r2.up();
        await tester.pump(const Duration(milliseconds: 700));
        expect(tester.takeException(), isNull);
      },
    );
  });
}
