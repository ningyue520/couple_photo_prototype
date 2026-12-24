import 'dart:io';
import 'dart:math' as math;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/widgets/detent_pinch_zoom_stage.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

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
      directTracking: true,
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

Future<
  ({
    AlbumLibraryStore library,
    MemoryInteractionStore interactions,
    ScrollController scrollController,
    AlbumModel album,
    ValueNotifier<int> hostRebuildTick,
  })
>
_pumpAlbumGrid(
  WidgetTester tester, {
  Size size = const Size(392, 800),
  bool chapterByDay = false,
  int photoCount = 120,
  int chapterSize = 25,
  bool disableAnimations = false,
  double scrollFraction = 0.45,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);

  final library = AlbumLibraryStore();
  final interactions = MemoryInteractionStore();
  final hostRebuildTick = ValueNotifier<int>(0);
  addTearDown(library.dispose);
  addTearDown(interactions.dispose);
  addTearDown(hostRebuildTick.dispose);

  final path = (await tester.runAsync(() async {
    final dir = await Directory.systemTemp.createTemp('album_pinch_s4_r2_');
    addTearDown(() => dir.delete(recursive: true));
    return writeTempTestPhoto(dir);
  }))!;

  final album = AlbumModel(
    albumId: 'pinch_s4_r2',
    title: 'Stage4 R2 Album',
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
        dateLabel: '2026.12.0${1 + (i ~/ chapterSize)}',
        aspectHint: 'portrait',
      ),
    ),
  );
  await tester.runAsync(() => library.load(initialSeedAlbum: album));

  Widget app = MaterialApp(
    home: ValueListenableBuilder<int>(
      valueListenable: hostRebuildTick,
      builder: (context, tick, _) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(1.0 + tick * 0.0001),
        ),
        child: AlbumPage(
          albumId: album.albumId,
          libraryStore: library,
          interactionStore: interactions,
        ),
      ),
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
    hostRebuildTick: hostRebuildTick,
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

Map<String, Rect> _visibleCardRects(WidgetTester tester, Rect stageBounds) {
  final out = <String, Rect>{};
  for (final card in tester.widgetList<GalleryPhotoCard>(
    find.byType(GalleryPhotoCard),
  )) {
    final rect = _cardRect(tester, card.photo.id);
    if (rect.overlaps(stageBounds)) {
      out[card.photo.id] = rect;
    }
  }
  return out;
}

String _pickCenterCardId(WidgetTester tester, {int? modulo, int? remainder}) {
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
    final dist =
        (_cardRect(tester, card.photo.id).center - stageCenter).distance;
    if (dist < bestDist) {
      bestDist = dist;
      bestId = card.photo.id;
    }
  }
  return bestId!;
}

double _maxRetainedNeighborJump(
  Map<String, Rect> before,
  Map<String, Rect> after, {
  required String excludeId,
}) {
  var maxJump = 0.0;
  for (final entry in before.entries) {
    if (entry.key == excludeId) continue;
    final afterRect = after[entry.key];
    if (afterRect == null) continue;
    final jump = (afterRect.center - entry.value.center).distance;
    if (jump > maxJump) maxJump = jump;
  }
  return maxJump;
}

Future<void> _pumpFrames(WidgetTester tester, int ms, {int stepMs = 16}) async {
  while (ms > 0) {
    final dt = math.min(ms, stepMs);
    await tester.pump(Duration(milliseconds: dt));
    ms -= dt;
  }
}

Future<String> _releaseThreeToTwo(
  WidgetTester tester, {
  int waitMs = 40,
}) async {
  final id = _pickCenterCardId(tester, modulo: 3, remainder: 1);
  final center = _cardRect(tester, id).center;
  final distance = _solveDistance(targetZ: 0.20, anchorIndex: 1.0);
  final a = await tester.startGesture(
    center - const Offset(90, 0),
    pointer: 710,
  );
  final b = await tester.startGesture(
    center + const Offset(90, 0),
    pointer: 711,
  );
  await tester.pump();
  await a.moveTo(center - Offset(distance / 2, 0));
  await b.moveTo(center + Offset(distance / 2, 0));
  await tester.pump(const Duration(milliseconds: 16));
  expect(_gridColumns(tester), 2);
  await a.up();
  await b.up();
  await tester.pump();
  if (waitMs > 0) await _pumpFrames(tester, waitMs);
  return id;
}

Future<({String topFocus, String secondId, String siblingId})>
_enterIndependentReturn(
  WidgetTester tester, {
  required int holdMs,
  int releaseWaitMs = 60,
  int firstWaitMs = 50,
  int basePtr = 100,
}) async {
  final topFocus = _pickCenterCardId(tester, modulo: 3, remainder: 1);
  final topIdx = int.parse(topFocus.substring(1));
  final secondIdx = topIdx + 4;
  final secondId = 'p$secondIdx';
  final siblingId = 'p${secondIdx.isEven ? secondIdx + 1 : secondIdx - 1}';
  final c = _cardRect(tester, topFocus).center;
  final d2 = _solveDistance(targetZ: 0.20, anchorIndex: 1.0);

  final a = await tester.startGesture(
    c - const Offset(90, 0),
    pointer: basePtr,
  );
  final b = await tester.startGesture(
    c + const Offset(90, 0),
    pointer: basePtr + 1,
  );
  await tester.pump();
  await a.moveTo(c - Offset(d2 / 2, 0));
  await b.moveTo(c + Offset(d2 / 2, 0));
  await tester.pump(const Duration(milliseconds: 16));
  expect(_gridColumns(tester), 2);
  await a.up();
  await b.up();
  await tester.pump();
  await _pumpFrames(tester, firstWaitMs);

  final grab = _cardRect(tester, secondId).center + const Offset(20, -30);
  final x = await tester.startGesture(
    grab - const Offset(70, 0),
    pointer: basePtr + 2,
  );
  final y = await tester.startGesture(
    grab + const Offset(70, 0),
    pointer: basePtr + 3,
  );
  await tester.pump();
  await _pumpFrames(tester, holdMs);
  await x.up();
  await y.up();
  await tester.pump();
  if (releaseWaitMs > 0) {
    await _pumpFrames(tester, releaseWaitMs);
  }
  return (topFocus: topFocus, secondId: secondId, siblingId: siblingId);
}

void main() {
  for (final bottom in [false, true]) {
    testWidgets('edge edit reanchors before crossing (bottom=$bottom)', (
      tester,
    ) async {
      final env = await _pumpAlbumGrid(
        tester,
        scrollFraction: bottom ? 1 : 0,
        photoCount: bottom ? 121 : 120,
      );
      final destination = env.library.createAlbum(
        title: 'Destination',
        initialPhotos: [env.album.photos.first.copyWith(id: 'destination_0')],
      );
      await tester.pumpAndSettle();
      final id = bottom
          ? _pickCenterCardId(tester, modulo: 3, remainder: 1)
          : 'p3';
      final center = _cardRect(tester, id).center;
      final a = await tester.startGesture(
        center - const Offset(0, 50),
        pointer: 991,
      );
      final b = await tester.startGesture(
        center + const Offset(0, 50),
        pointer: 992,
      );
      await tester.pump();
      env.library.movePhotos(
        fromAlbumId: env.album.albumId,
        toAlbumId: destination.albumId,
        photoIds: ['p0'],
      );
      await tester.pump();
      final position = env.scrollController.position;
      expect(position.pixels, bottom ? position.maxScrollExtent : 0);
      var distance = 100.0;
      var crossed = false;
      for (var step = 0; step < 800; step++) {
        final before = _cardRect(tester, id);
        final previousColumns = _gridColumns(tester);
        distance += 0.1;
        await a.moveTo(center - Offset(0, distance / 2));
        await b.moveTo(center + Offset(0, distance / 2));
        await tester.pump(const Duration(milliseconds: 16));
        if (_gridColumns(tester) != previousColumns) {
          crossed = true;
          final after = _cardRect(tester, id);
          expect((after.center - before.center).distance, lessThan(1.0));
          break;
        }
      }
      expect(crossed, isTrue);
      await a.up();
      await b.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('an edit during another row return preserves both rows', (
    tester,
  ) async {
    final env = await _pumpAlbumGrid(tester);
    final dest = env.library.createAlbum(
      title: 'Destination',
      initialPhotos: [env.album.photos.first.copyWith(id: 'destination_0')],
    );
    await tester.pumpAndSettle();
    final first = await _releaseThreeToTwo(tester);
    final index = int.parse(first.substring(1));
    final id = 'p${index + 4}';
    final center = _cardRect(tester, id).center + const Offset(20, -30);
    final a = await tester.startGesture(center - const Offset(70, 0));
    final b = await tester.startGesture(center + const Offset(70, 0));
    await tester.pump();
    final held = _cardRect(tester, id).center;
    final old = _cardRect(tester, first).center;
    env.library.movePhotos(
      fromAlbumId: env.album.albumId,
      toAlbumId: dest.albumId,
      photoIds: ['p${index + 1}'],
    );
    await tester.pump();
    final after = _cardRect(tester, id).center;
    final oldAfter = _cardRect(tester, first).center;
    await a.up();
    await b.up();
    await tester.pump();
    final released = _cardRect(tester, first).center;
    await tester.pumpAndSettle();
    expect((after - held).distance, lessThan(1));
    expect((oldAfter - old).distance, lessThan(1));
    expect((released - oldAfter).distance, lessThan(1));
  });

  testWidgets('overlap regrab keeps the painted card still', (tester) async {
    await _pumpAlbumGrid(tester);
    final id = await _releaseThreeToTwo(tester, waitMs: 0);
    final below = 'p${int.parse(id.substring(1)) - 3}';
    final before = _cardRect(tester, id);
    final overlap = before.intersect(_cardRect(tester, below));
    expect(overlap.width, greaterThan(10));
    final a = await tester.startGesture(overlap.center - const Offset(0, 50));
    final b = await tester.startGesture(overlap.center + const Offset(0, 50));
    await tester.pump();
    await _pumpFrames(tester, 80);
    final after = _cardRect(tester, id);
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
    expect((before.center - after.center).distance, lessThan(1));
  });


  testWidgets('the last painted focal card wins overlapping taps', (
    tester,
  ) async {
    await _pumpAlbumGrid(tester);
    final id = await _releaseThreeToTwo(tester, waitMs: 0);
    final sibling = 'p${int.parse(id.substring(1)) - 1}';
    final card = tester.renderObject(
      find.byWidgetPredicate((w) => w is GalleryPhotoCard && w.photo.id == id),
    );
    for (var frame = 0; frame < 3; frame++) {
      final overlap = _cardRect(tester, id).intersect(_cardRect(tester, sibling));
      expect(overlap.width, greaterThan(6));
      final hits = tester.hitTestOnBinding(overlap.center).path;
      expect(hits.any((hit) => identical(hit.target, card)), isTrue);
      await tester.pump(const Duration(milliseconds: 8));
    }
    await tester.pumpAndSettle();
  });

  for (final column in [0, 1]) {
    testWidgets('held column $column stays anchored across a preceding removal', (
      tester,
    ) async {
      final env = await _pumpAlbumGrid(tester);
      final dest = env.library.createAlbum(
        title: 'Destination',
        initialPhotos: [env.album.photos.first.copyWith(id: 'destination_0')],
      );
      await tester.pumpAndSettle();
      final id = _pickCenterCardId(tester, modulo: 3, remainder: column);
      final center = _cardRect(tester, id).center;
      final a = await tester.startGesture(
        center - const Offset(0, 60),
        pointer: 991,
      );
      final b = await tester.startGesture(
        center + const Offset(0, 60),
        pointer: 992,
      );
      await tester.pump();
      env.library.movePhotos(
        fromAlbumId: env.album.albumId,
        toAlbumId: dest.albumId,
        photoIds: ['p0'],
      );
      await tester.pump();
      final held = _cardRect(tester, id).center;
      await a.up();
      await b.up();
      await tester.pumpAndSettle();
      final slot = _cardRect(tester, id);
      expect((held - center).distance, lessThan(1.0));
      expect(
        slot.center.dx,
        column == 0 ? greaterThan(center.dx) : lessThan(center.dx),
      );
    });
  }

  group('Stage 4 and 5 rebuild handoffs', () {
    for (final scenario in [
      'R4-1A',
      'R4-1B',
      'R4-2A',
      'R4-2B',
      'R4-2C',
      'R4-4A',
      'R4-4B',
    ]) {
      testWidgets('$scenario preserves painted positions across rebuild', (
        tester,
      ) async {
        final chapter = scenario == 'R4-2C';
        final env = await _pumpAlbumGrid(
          tester,
          chapterByDay: chapter,
          chapterSize: chapter ? 17 : 25,
        );
        final focal = await _releaseThreeToTwo(tester);
        final index = int.parse(focal.substring(1));
        final sibling = 'p${index.isEven ? index + 1 : index - 1}';
        final other = 'p${index + 4}';
        final flying = 'p${index + 2}';
        String grabbed;
        String observed;
        if (scenario.startsWith('R4-1')) {
          grabbed = sibling;
          observed = sibling;
        } else if (scenario.startsWith('R4-2')) {
          grabbed = chapter
              ? tester
                    .widgetList<GalleryPhotoCard>(find.byType(GalleryPhotoCard))
                    .lastWhere(
                      (card) =>
                          card.photo.dateLabel !=
                          env.album.photos[index].dateLabel,
                    )
                    .photo
                    .id
              : other;
          observed = focal;
        } else {
          grabbed = scenario == 'R4-4A' ? focal : other;
          observed = scenario == 'R4-4A' ? other : flying;
        }
        final center = _cardRect(tester, grabbed).center;
        final stage = tester.getRect(find.byType(DetentPinchZoomStage<int>));
        expect(stage.contains(center - const Offset(0, 45)), isTrue);
        expect(stage.contains(center + const Offset(0, 45)), isTrue);
        final a = await tester.startGesture(
          center - const Offset(0, 45),
          pointer: 720,
        );
        final b = await tester.startGesture(
          center + const Offset(0, 45),
          pointer: 721,
        );
        await tester.pump();
        if (scenario == 'R4-1B') {
          await _pumpFrames(tester, 48);
          await a.up();
          await b.up();
          await tester.pump();
          await _pumpFrames(tester, 32);
        } else if (scenario.startsWith('R4-2')) {
          await _pumpFrames(tester, chapter ? 24 : 32);
        } else if (scenario.startsWith('R4-4')) {
          await _pumpFrames(tester, 16);
        }
        final before = _cardRect(tester, observed).center;
        if (scenario == 'R4-2B') {
          env.library.addPhotoItemsToAlbum(env.album.albumId, [
            env.album.photos.first.copyWith(id: 'tail_added_r42b'),
          ]);
        } else {
          env.hostRebuildTick.value++;
        }
        await tester.pump();
        expect(
          (_cardRect(tester, observed).center - before).distance,
          lessThan(1.0),
          reason: '$scenario must preserve $observed on rebuild',
        );
        if (scenario != 'R4-1B') {
          await a.up();
          await b.up();
        }
        await tester.pumpAndSettle();
        if (!chapter || index % 17 != 16) {
          final alignedSibling = chapter
              ? 'p${index + (index % 17 % 2 == 0 ? 1 : -1)}'
              : sibling;
          expect(
            _cardRect(tester, focal).top,
            closeTo(_cardRect(tester, alignedSibling).top, 0.5),
            reason: '$scenario must finish aligned',
          );
        }
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('R4-3 invalidates a stale row before reverse crossing', (
      tester,
    ) async {
      final env = await _pumpAlbumGrid(tester);
      final destination = env.library.createAlbum(
        title: 'Destination',
        initialPhotos: [env.album.photos.first.copyWith(id: 'destination_0')],
      );
      await tester.pumpAndSettle();
      final focal = await _releaseThreeToTwo(tester);
      env.library.movePhotos(
        fromAlbumId: env.album.albumId,
        toAlbumId: destination.albumId,
        photoIds: ['p0'],
      );
      await tester.pump();
      await _pumpFrames(tester, 16);
      final center = _cardRect(tester, focal).center;
      final a = await tester.startGesture(
        center - const Offset(0, 60),
        pointer: 730,
      );
      final b = await tester.startGesture(
        center + const Offset(0, 60),
        pointer: 731,
      );
      await tester.pump();
      var distance = 120.0;
      var crossed = false;
      for (var step = 0; step < 700; step++) {
        final before = _cardRect(tester, focal);
        final previousColumns = _gridColumns(tester);
        distance -= distance > 96 ? 1.5 : 0.1;
        if (distance < 40) break;
        await a.moveTo(center - Offset(0, distance / 2));
        await b.moveTo(center + Offset(0, distance / 2));
        await tester.pump(const Duration(milliseconds: 16));
        if (_gridColumns(tester) != previousColumns) {
          crossed = true;
          expect(_gridColumns(tester), 3);
          final after = _cardRect(tester, focal);
          expect((after.center.dx - before.center.dx).abs(), lessThan(1.0));
          expect((after.center.dy - before.center.dy).abs(), lessThan(1.0));
          break;
        }
      }
      expect(
        crossed,
        isTrue,
        reason: 'R4-3 must cross from two to three columns',
      );
      await a.up();
      await b.up();
      await tester.pumpAndSettle();
      final index = int.parse(focal.substring(1));
      final sibling = 'p${index + ((index - 1) % 3 == 2 ? -1 : 1)}';
      expect(
        _cardRect(tester, focal).top,
        closeTo(_cardRect(tester, sibling).top, 0.5),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('1. Different re-grab delays (0ms..post-settle)', () {
    testWidgets(
      're-grabbing at 0, 16, 30, 50, 80, 105, 150, 210 (near end), and 500ms (finished) keeps contact, first micro-move, and off-center reverse switch < 1px',
      (tester) async {
        const delays = <int>[0, 16, 30, 50, 80, 105, 150, 210, 500];
        var ptr = 100;
        for (final delayMs in delays) {
          await _pumpAlbumGrid(tester, size: const Size(392, 800));
          final stageRect = tester.getRect(
            find.byType(DetentPinchZoomStage<int>),
          );
          final focalId = _pickCenterCardId(tester, modulo: 3, remainder: 1);
          final startCenter = _cardRect(tester, focalId).center;

          // 使用固定指距（180 -> 236）触发 3 -> 2 跨档（约 z≈0.22），避免越界且不依赖反求算法
          final g1 = await tester.startGesture(
            startCenter - const Offset(90, 0),
            pointer: ptr++,
          );
          final g2 = await tester.startGesture(
            startCenter + const Offset(90, 0),
            pointer: ptr++,
          );
          await tester.pump();
          await g1.moveTo(startCenter - const Offset(118, 0));
          await g2.moveTo(startCenter + const Offset(118, 0));
          await tester.pump(const Duration(milliseconds: 16));
          expect(_gridColumns(tester), 2);
          await g1.up();
          await g2.up();
          await tester.pump();
          if (delayMs > 0) {
            await tester.pump(Duration(milliseconds: delayMs));
          }

          final beforeGrab = _cardRect(tester, focalId);
          // 故意在照片偏上方 50px + 偏左 30px 处落指（非中心）
          final grabPoint = beforeGrab.center + const Offset(-30, -50);
          final r1 = await tester.startGesture(
            grabPoint - const Offset(90, 0),
            pointer: ptr++,
          );
          final r2 = await tester.startGesture(
            grabPoint + const Offset(90, 0),
            pointer: ptr++,
          );
          await tester.pump();
          final afterGrab = _cardRect(tester, focalId);
          expect(
            (afterGrab.center - beforeGrab.center).distance,
            lessThan(1.0),
            reason: 'delay=${delayMs}ms 落指瞬间跳变须 < 1px',
          );
          expect(
            (afterGrab.width - beforeGrab.width).abs(),
            lessThan(0.5),
            reason: 'delay=${delayMs}ms 落指瞬间缩放比例不得突变',
          );

          // 首次微小移动不得反跳
          await r1.moveBy(const Offset(0, 0.2));
          await r2.moveBy(const Offset(0, 0.2));
          await tester.pump(const Duration(milliseconds: 16));
          final afterMicro = _cardRect(tester, focalId);
          expect(
            (afterMicro.center - afterGrab.center).distance,
            lessThan(0.6),
            reason: 'delay=${delayMs}ms 首次微移不得反跳',
          );

          // 反向缩小切回 3 列，在临界点按 0.05px 步进验证新捏住点横纵双向 < 1px 与保留邻图 < 1px
          final movedPoint = grabPoint + const Offset(0, 0.2);
          final fx = (movedPoint.dx - afterMicro.left) / afterMicro.width;
          final fy = (movedPoint.dy - afterMicro.top) / afterMicro.height;
          var switched = false;
          var dist = 180.0;
          for (var step = 0; step < 700; step++) {
            final prevCols = _gridColumns(tester);
            final before = _cardRect(tester, focalId);
            final beforeAll = _visibleCardRects(tester, stageRect);
            // 先快进到临界前，再精细步进 0.05px
            final nextDist = dist > 154.0 ? dist - 2.0 : dist - 0.05;
            if (nextDist < 96.0) break;
            dist = nextDist;
            await r1.moveTo(movedPoint - Offset(dist / 2, 0));
            await r2.moveTo(movedPoint + Offset(dist / 2, 0));
            await tester.pump(const Duration(milliseconds: 16));
            final after = _cardRect(tester, focalId);
            if (prevCols != _gridColumns(tester)) {
              switched = true;
              final jumpX =
                  (after.left + fx * after.width) -
                  (before.left + fx * before.width);
              final jumpY =
                  (after.top + fy * after.height) -
                  (before.top + fy * before.height);
              final sizeJump = (after.width - before.width).abs();
              final neighborJump = _maxRetainedNeighborJump(
                beforeAll,
                _visibleCardRects(tester, stageRect),
                excludeId: focalId,
              );
              expect(
                jumpX.abs(),
                lessThan(1.0),
                reason: 'delay=${delayMs}ms 反向换列横向跳变须 < 1px',
              );
              expect(
                jumpY.abs(),
                lessThan(1.0),
                reason: 'delay=${delayMs}ms 反向换列纵向跳变须 < 1px',
              );
              expect(
                sizeJump,
                lessThan(1.0),
                reason: 'delay=${delayMs}ms 跨档照片宽度须连续',
              );
              expect(
                neighborJump,
                lessThan(1.0),
                reason: 'delay=${delayMs}ms 保留邻图跨档位移须 < 1px',
              );
              break;
            }
          }
          expect(switched, isTrue, reason: 'delay=${delayMs}ms 须成功切回 3 列');
          expect(_gridColumns(tester), 3);

          await r1.up();
          await r2.up();
          await tester.pumpAndSettle();
          await tester.pump(const Duration(milliseconds: 900));
        }
      },
    );
  });

  group('2. Different re-grab positions (corners, sibling, other row, cross-screen)', () {
    testWidgets(
      're-grabbing same photo at top, bottom, left, right, and all 4 corners preserves both X and Y < 1px on reverse switch',
      (tester) async {
        // 相对照片宽高的归一化偏移（覆盖中心、四边、四角）
        const relTargets = <Offset>[
          Offset(0.50, 0.50),
          Offset(0.50, 0.14),
          Offset(0.50, 0.86),
          Offset(0.14, 0.50),
          Offset(0.86, 0.50),
          Offset(0.14, 0.14),
          Offset(0.86, 0.14),
          Offset(0.14, 0.86),
          Offset(0.86, 0.86),
        ];
        var ptr = 300;
        for (final rel in relTargets) {
          await _pumpAlbumGrid(tester, size: const Size(392, 800));
          final focalId = _pickCenterCardId(tester, modulo: 3, remainder: 1);
          final startCenter = _cardRect(tester, focalId).center;

          final g1 = await tester.startGesture(
            startCenter - const Offset(90, 0),
            pointer: ptr++,
          );
          final g2 = await tester.startGesture(
            startCenter + const Offset(90, 0),
            pointer: ptr++,
          );
          await tester.pump();
          final d2 = _solveDistance(targetZ: 0.20, anchorIndex: 1.0);
          await g1.moveTo(startCenter - Offset(d2 / 2, 0));
          await g2.moveTo(startCenter + Offset(d2 / 2, 0));
          await tester.pump(const Duration(milliseconds: 16));
          expect(_gridColumns(tester), 2);
          await g1.up();
          await g2.up();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 105));

          final preRect = _cardRect(tester, focalId);
          final grab = Offset(
            preRect.left + preRect.width * rel.dx,
            preRect.top + preRect.height * rel.dy,
          );
          // 保持两指落点均在屏幕内
          final halfSpan = math.min(
            80.0,
            math.min(grab.dx - 8.0, 392.0 - 8.0 - grab.dx),
          ).clamp(36.0, 80.0);
          final r1 = await tester.startGesture(
            grab - Offset(halfSpan, 0),
            pointer: ptr++,
          );
          final r2 = await tester.startGesture(
            grab + Offset(halfSpan, 0),
            pointer: ptr++,
          );
          await tester.pump();
          final postRect = _cardRect(tester, focalId);
          expect(
            (postRect.center - preRect.center).distance,
            lessThan(0.5),
            reason: 'rel=$rel 落指瞬间不得跳变',
          );

          final fx = (grab.dx - postRect.left) / postRect.width;
          final fy = (grab.dy - postRect.top) / postRect.height;
          final startDist = halfSpan * 2.0;
          var switched = false;
          for (var step = 1; step <= 260; step++) {
            final ratio = step < 25
                ? 1.0 - step * 0.005
                : (1.0 - 25 * 0.005) - (step - 25) * 0.0004;
            final dist = startDist * ratio;
            if (dist < 28.0) break;
            final prevCols = _gridColumns(tester);
            final before = _cardRect(tester, focalId);
            await r1.moveTo(grab - Offset(dist / 2, 0));
            await r2.moveTo(grab + Offset(dist / 2, 0));
            await tester.pump(const Duration(milliseconds: 16));
            final after = _cardRect(tester, focalId);
            if (prevCols != _gridColumns(tester)) {
              switched = true;
              final jumpX =
                  (after.left + fx * after.width) -
                  (before.left + fx * before.width);
              final jumpY =
                  (after.top + fy * after.height) -
                  (before.top + fy * before.height);
              expect(
                jumpX.abs(),
                lessThan(1.0),
                reason: 'rel=$rel 反向换列 X 跳变须 < 1px',
              );
              expect(
                jumpY.abs(),
                lessThan(1.0),
                reason: 'rel=$rel 反向换列 Y 跳变须 < 1px',
              );
              break;
            }
          }
          expect(switched, isTrue, reason: 'rel=$rel 须触发反向换列');
          await r1.cancel();
          await r2.cancel();
          await tester.pumpAndSettle();
          await tester.pump(const Duration(milliseconds: 900));
        }
      },
    );

    testWidgets(
      're-grabbing same-row sibling photo and different-row photo during row settle never jumps or drifts while held',
      (tester) async {
        // A) 同物理行相邻照片接管：静止按住不得滑走，反向跨档横纵 < 1px
        await _pumpAlbumGrid(tester, size: const Size(392, 800));
        final focalId = _pickCenterCardId(tester, modulo: 3, remainder: 1);
        final focalIdx = int.parse(focalId.substring(1));
        // 2 列下同行相邻照片（偶配 +1，奇配 -1）
        final siblingId = 'p${focalIdx.isEven ? focalIdx + 1 : focalIdx - 1}';
        final startCenter = _cardRect(tester, focalId).center;

        final g1 = await tester.startGesture(
          startCenter - const Offset(90, 0),
          pointer: 500,
        );
        final g2 = await tester.startGesture(
          startCenter + const Offset(90, 0),
          pointer: 501,
        );
        await tester.pump();
        final d2 = _solveDistance(targetZ: 0.20, anchorIndex: 1.0);
        await g1.moveTo(startCenter - Offset(d2 / 2, 0));
        await g2.moveTo(startCenter + Offset(d2 / 2, 0));
        await tester.pump(const Duration(milliseconds: 16));
        expect(_gridColumns(tester), 2);
        await g1.up();
        await g2.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));

        final sibBefore = _cardRect(tester, siblingId);
        // 取同行相邻照片在屏内可见区域的偏下位置，竖向落指保证双指均在视口内
        final sibGrab = Offset(
          sibBefore.center.dx.clamp(24.0, 368.0),
          sibBefore.center.dy + 35.0,
        );
        final s1 = await tester.startGesture(
          sibGrab - const Offset(0, 60),
          pointer: 502,
        );
        final s2 = await tester.startGesture(
          sibGrab + const Offset(0, 60),
          pointer: 503,
        );
        await tester.pump();
        final sibAtContact = _cardRect(tester, siblingId);
        expect(
          (sibAtContact.center - sibBefore.center).distance,
          lessThan(0.5),
          reason: '同行相邻照片接管落指不得跳变',
        );
        // 静止按住 120ms，同行相邻照片不得被残留归位动画从指下抽走
        await tester.pump(const Duration(milliseconds: 120));
        final sibAfterHold = _cardRect(tester, siblingId);
        expect(
          (sibAfterHold.center - sibAtContact.center).distance,
          lessThan(0.5),
          reason: '同行相邻照片被双指静止按住期间不得滑走',
        );

        final fx = (sibGrab.dx - sibAfterHold.left) / sibAfterHold.width;
        final fy = (sibGrab.dy - sibAfterHold.top) / sibAfterHold.height;
        var switched = false;
        for (var step = 1; step <= 260; step++) {
          final dist = step < 25 ? 120.0 - step * 0.6 : 105.0 - (step - 25) * 0.05;
          if (dist < 40.0) break;
          final prevCols = _gridColumns(tester);
          final before = _cardRect(tester, siblingId);
          await s1.moveTo(sibGrab - Offset(0, dist / 2));
          await s2.moveTo(sibGrab + Offset(0, dist / 2));
          await tester.pump(const Duration(milliseconds: 16));
          final after = _cardRect(tester, siblingId);
          if (prevCols != _gridColumns(tester)) {
            switched = true;
            expect(
              ((after.left + fx * after.width) -
                      (before.left + fx * before.width))
                  .abs(),
              lessThan(1.0),
              reason: '同行相邻照片反向跨档横向跳变须 < 1px',
            );
            expect(
              ((after.top + fy * after.height) -
                      (before.top + fy * before.height))
                  .abs(),
              lessThan(1.0),
              reason: '同行相邻照片反向跨档纵向跳变须 < 1px',
            );
            break;
          }
        }
        expect(switched, isTrue);
        await s1.up();
        await s2.up();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 900));

        // B) 不同行照片接管 + 反向换列 < 1px
        await _pumpAlbumGrid(tester, size: const Size(392, 800));
        final topFocus = _pickCenterCardId(tester, modulo: 3, remainder: 1);
        final topIdx = int.parse(topFocus.substring(1));
        final otherRowId = 'p${topIdx + 4}';
        final c = _cardRect(tester, topFocus).center;

        final a = await tester.startGesture(c - const Offset(90, 0), pointer: 510);
        final b = await tester.startGesture(c + const Offset(90, 0), pointer: 511);
        await tester.pump();
        await a.moveTo(c - Offset(d2 / 2, 0));
        await b.moveTo(c + Offset(d2 / 2, 0));
        await tester.pump(const Duration(milliseconds: 16));
        expect(_gridColumns(tester), 2);
        await a.up();
        await b.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final otherBefore = _cardRect(tester, otherRowId);
        final otherGrab = otherBefore.center + const Offset(20, -30);
        final x = await tester.startGesture(
          otherGrab - const Offset(70, 0),
          pointer: 512,
        );
        final y = await tester.startGesture(
          otherGrab + const Offset(70, 0),
          pointer: 513,
        );
        await tester.pump();
        final otherAfter = _cardRect(tester, otherRowId);
        expect(
          (otherAfter.center - otherBefore.center).distance,
          lessThan(1.0),
          reason: '不同行照片接管落指瞬间不得跳变',
        );
        await tester.pump(const Duration(milliseconds: 120));
        final otherAfterHold = _cardRect(tester, otherRowId);
        expect(
          (otherAfterHold.center - otherAfter.center).distance,
          lessThan(0.5),
          reason: '不同行飞行中照片被双指静止按住期间不得滑走',
        );

        final ofx = (otherGrab.dx - otherAfterHold.left) / otherAfterHold.width;
        final ofy = (otherGrab.dy - otherAfterHold.top) / otherAfterHold.height;
        var otherSwitched = false;
        for (var step = 1; step <= 260; step++) {
          final dist = step < 25 ? 140.0 - step * 0.7 : 122.5 - (step - 25) * 0.05;
          if (dist < 40.0) break;
          final prevCols = _gridColumns(tester);
          final before = _cardRect(tester, otherRowId);
          await x.moveTo(otherGrab - Offset(dist / 2, 0));
          await y.moveTo(otherGrab + Offset(dist / 2, 0));
          await tester.pump(const Duration(milliseconds: 16));
          final after = _cardRect(tester, otherRowId);
          if (prevCols != _gridColumns(tester)) {
            otherSwitched = true;
            expect(
              ((after.left + ofx * after.width) -
                      (before.left + ofx * before.width))
                  .abs(),
              lessThan(1.0),
            );
            expect(
              ((after.top + ofy * after.height) -
                      (before.top + ofy * before.height))
                  .abs(),
              lessThan(1.0),
            );
            break;
          }
        }
        expect(otherSwitched, isTrue);
        await x.up();
        await y.up();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 900));
      },
    );

    testWidgets(
      'cross-screen distant takeovers (top<->bottom, left<->right) have < 1px contact jump, smooth micro-move, and smooth settle back to native geometry',
      (tester) async {
        const pairs = <(String, Offset, Offset)>[
          ('top->bottom', Offset(196, 180), Offset(196, 700)),
          ('bottom->top', Offset(196, 700), Offset(196, 180)),
          ('left->right', Offset(64, 400), Offset(328, 400)),
          ('right->left', Offset(328, 400), Offset(64, 400)),
        ];
        var ptr = 600;
        for (final entry in pairs) {
          await _pumpAlbumGrid(tester, size: const Size(392, 800));
          final id = _pickCenterCardId(tester, modulo: 3, remainder: 1);
          final nativeRect = _cardRect(tester, id);
          final c1 = entry.$2;
          final c2 = entry.$3;
          // 垂直起手两指以避免左右贴边越出视口
          final a = await tester.startGesture(
            c1 - const Offset(0, 70),
            pointer: ptr++,
          );
          final b = await tester.startGesture(
            c1 + const Offset(0, 70),
            pointer: ptr++,
          );
          await tester.pump();
          // 固定指距 140 -> 164（约放大至 z≈0.47，未跨档保持 3 列）
          await a.moveTo(c1 - const Offset(0, 82));
          await b.moveTo(c1 + const Offset(0, 82));
          await tester.pump(const Duration(milliseconds: 16));
          expect(_gridColumns(tester), 3);
          await a.up();
          await b.up();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 30));

          final before = _cardRect(tester, id);
          final x = await tester.startGesture(
            c2 - const Offset(0, 70),
            pointer: ptr++,
          );
          final y = await tester.startGesture(
            c2 + const Offset(0, 70),
            pointer: ptr++,
          );
          await tester.pump();
          final after = _cardRect(tester, id);
          expect(_gridColumns(tester), 3);
          expect(
            (after.center - before.center).distance,
            lessThan(1.0),
            reason: '${entry.$1} 远距离换区接管落指跳变须 < 1px',
          );
          expect(
            (after.width - before.width).abs(),
            lessThan(0.5),
            reason: '${entry.$1} 落指缩放比例不得突变',
          );

          // 首次微移连续、无反跳
          await x.moveBy(const Offset(0.2, 0.2));
          await y.moveBy(const Offset(0.2, 0.2));
          await tester.pump(const Duration(milliseconds: 16));
          final afterMicro = _cardRect(tester, id);
          expect(
            (afterMicro.center - after.center).distance,
            lessThan(0.6),
            reason: '${entry.$1} 首次微移不得反跳',
          );

          // 捏回约原始倍率附近（固定指距 140 -> 122，z 约回到 1.00 附近、保持 3 列且存在历史平移补偿）后松手：
          // 须通过平滑弹簧归位，不得 1 帧瞬跳归零
          await x.moveTo(c2 - const Offset(0, 61));
          await y.moveTo(c2 + const Offset(0, 61));
          await tester.pump(const Duration(milliseconds: 16));
          expect(_gridColumns(tester), 3);
          final beforeRelease = _cardRect(tester, id);
          await x.up();
          await y.up();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 16));
          final firstSettleFrame = _cardRect(tester, id);
          expect(
            (firstSettleFrame.center - beforeRelease.center).distance,
            lessThan(18.0),
            reason: '${entry.$1} 捏回目标档位附近松手时残余平移须平滑归位，不得 1 帧瞬跳',
          );
          await tester.pumpAndSettle();
          final settled = _cardRect(tester, id);
          expect((settled.width - nativeRect.width).abs(), lessThan(0.5));
          await tester.pump(const Duration(milliseconds: 900));
        }
      },
    );
  });

  group('3. Directions, boundary rebound takeover & multi-round stress', () {
    testWidgets(
      '3->4->3 off-center re-grab, 2->3->4 / 4->3->2 chains, and over-zoom / over-shrink boundary rebound takeovers are continuous',
      (tester) async {
        // A) 3 -> 4 -> 3（缩小后偏心重锚再放大切回 3 列）
        await _pumpAlbumGrid(tester, size: const Size(392, 800));
        final focalId = _pickCenterCardId(tester, modulo: 3, remainder: 1);
        final c = _cardRect(tester, focalId).center;
        final g1 = await tester.startGesture(c - const Offset(90, 0), pointer: 700);
        final g2 = await tester.startGesture(c + const Offset(90, 0), pointer: 701);
        await tester.pump();
        final d4 = _solveDistance(targetZ: 1.80, anchorIndex: 1.0);
        await g1.moveTo(c - Offset(d4 / 2, 0));
        await g2.moveTo(c + Offset(d4 / 2, 0));
        await tester.pump(const Duration(milliseconds: 16));
        expect(_gridColumns(tester), 4);
        await g1.up();
        await g2.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));

        final pre4 = _cardRect(tester, focalId);
        final grab4 = pre4.center + const Offset(22, -26);
        final r1 = await tester.startGesture(
          grab4 - const Offset(60, 0),
          pointer: 702,
        );
        final r2 = await tester.startGesture(
          grab4 + const Offset(60, 0),
          pointer: 703,
        );
        await tester.pump();
        final at4 = _cardRect(tester, focalId);
        expect((at4.center - pre4.center).distance, lessThan(0.5));

        final fx = (grab4.dx - at4.left) / at4.width;
        final fy = (grab4.dy - at4.top) / at4.height;
        var backTo3 = false;
        for (var step = 1; step <= 260; step++) {
          final dist = step < 25 ? 120.0 + step * 0.8 : 140.0 + (step - 25) * 0.05;
          final prevCols = _gridColumns(tester);
          final before = _cardRect(tester, focalId);
          await r1.moveTo(grab4 - Offset(dist / 2, 0));
          await r2.moveTo(grab4 + Offset(dist / 2, 0));
          await tester.pump(const Duration(milliseconds: 16));
          final after = _cardRect(tester, focalId);
          if (prevCols == 4 && _gridColumns(tester) == 3) {
            backTo3 = true;
            expect(
              ((after.left + fx * after.width) -
                      (before.left + fx * before.width))
                  .abs(),
              lessThan(1.0),
            );
            expect(
              ((after.top + fy * after.height) -
                      (before.top + fy * before.height))
                  .abs(),
              lessThan(1.0),
            );
            break;
          }
        }
        expect(backTo3, isTrue);
        await r1.up();
        await r2.up();
        await tester.pumpAndSettle();

        // B) 2 列最小边界越界回弹期间接管 + 首次微移不得因二次 rubberBand 反跳
        final cB = _cardRect(tester, focalId).center;
        final b1 = await tester.startGesture(cB - const Offset(60, 0), pointer: 710);
        final b2 = await tester.startGesture(cB + const Offset(60, 0), pointer: 711);
        await tester.pump();
        // 先推到 2 列并继续强烈放大越界
        await b1.moveTo(cB - const Offset(165, 0));
        await b2.moveTo(cB + const Offset(165, 0));
        await tester.pump(const Duration(milliseconds: 16));
        expect(_gridColumns(tester), 2);
        await b1.up();
        await b2.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));

        final beforeMinTake = _cardRect(tester, focalId);
        const takeAtBottom = Offset(196, 680);
        final m1 = await tester.startGesture(
          takeAtBottom - const Offset(70, 0),
          pointer: 712,
        );
        final m2 = await tester.startGesture(
          takeAtBottom + const Offset(70, 0),
          pointer: 713,
        );
        await tester.pump();
        final afterMinTake = _cardRect(tester, focalId);
        expect(
          (afterMinTake.center - beforeMinTake.center).distance,
          lessThan(1.0),
          reason: '最小列边界回弹期远距离接管落指不得跳变',
        );
        await m1.moveBy(const Offset(-0.1, 0));
        await m2.moveBy(const Offset(0.1, 0));
        await tester.pump(const Duration(milliseconds: 16));
        final afterMinMicro = _cardRect(tester, focalId);
        expect(
          (afterMinMicro.width - afterMinTake.width).abs(),
          lessThan(0.8),
          reason: '越界边界回弹接管后首次微移不得因二次 rubberBand 发生缩放反跳',
        );
        expect(
          (afterMinMicro.center - afterMinTake.center).distance,
          lessThan(1.0),
        );
        // 继续从 2 -> 3 -> 4 连续缩小两档
        await m1.moveTo(takeAtBottom - const Offset(28, 0));
        await m2.moveTo(takeAtBottom + const Offset(28, 0));
        await tester.pump(const Duration(milliseconds: 16));
        expect(_gridColumns(tester), 4);
        await m1.up();
        await m2.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));

        // C) 4 列最大边界越界回弹期接管 + 反向 4 -> 3 -> 2
        final k1 = await tester.startGesture(
          const Offset(196, 220) - const Offset(110, 0),
          pointer: 714,
        );
        final k2 = await tester.startGesture(
          const Offset(196, 220) + const Offset(110, 0),
          pointer: 715,
        );
        await tester.pump();
        await k1.moveTo(const Offset(196, 220) - const Offset(45, 0));
        await k2.moveTo(const Offset(196, 220) + const Offset(45, 0));
        await tester.pump(const Duration(milliseconds: 16));
        await k1.up();
        await k2.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));

        final refId4 = _pickCenterCardId(tester);
        final beforeMaxTake = _cardRect(tester, refId4);
        final n1 = await tester.startGesture(
          const Offset(196, 650) - const Offset(50, 0),
          pointer: 716,
        );
        final n2 = await tester.startGesture(
          const Offset(196, 650) + const Offset(50, 0),
          pointer: 717,
        );
        await tester.pump();
        final afterMaxTake = _cardRect(tester, refId4);
        expect((afterMaxTake.center - beforeMaxTake.center).distance, lessThan(1.0));
        await n1.moveBy(const Offset(0.1, 0));
        await n2.moveBy(const Offset(-0.1, 0));
        await tester.pump(const Duration(milliseconds: 16));
        final afterMaxMicro = _cardRect(tester, refId4);
        expect((afterMaxMicro.width - afterMaxTake.width).abs(), lessThan(0.8));
        // 从 4 -> 3 -> 2 连续放大返回 2 列
        await n1.moveTo(const Offset(196, 650) - const Offset(165, 0));
        await n2.moveTo(const Offset(196, 650) + const Offset(165, 0));
        await tester.pump(const Duration(milliseconds: 16));
        expect(_gridColumns(tester), 2);
        await n1.up();
        await n2.up();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 900));
      },
    );

    testWidgets(
      '8-round continuous zoom/release/far-takeover stress test has zero cumulative drift, unlocks single-finger scroll immediately, and opens no viewer or selection',
      (tester) async {
        final env = await _pumpAlbumGrid(tester, size: const Size(392, 800));
        final sc = env.scrollController;
        final baseId = _pickCenterCardId(tester, modulo: 3, remainder: 1);
        final native3Width = _cardRect(tester, baseId).width;

        const centers = <Offset>[
          Offset(196, 190),
          Offset(196, 690),
          Offset(90, 380),
          Offset(302, 520),
          Offset(196, 260),
          Offset(196, 640),
          Offset(110, 480),
          Offset(280, 260),
        ];

        var ptr = 800;
        for (var round = 0; round < centers.length; round++) {
          final c = centers[round];
          final refId = _pickCenterCardId(tester);
          final beforeTake = _cardRect(tester, refId);
          final p1 = await tester.startGesture(
            c - const Offset(0, 75),
            pointer: ptr++,
          );
          final p2 = await tester.startGesture(
            c + const Offset(0, 75),
            pointer: ptr++,
          );
          await tester.pump();
          final afterTake = _cardRect(tester, refId);
          expect(
            (afterTake.center - beforeTake.center).distance,
            lessThan(1.0),
            reason: '第 ${round + 1} 轮连续接管落指不得累计跳变',
          );

          // 交替放大/缩小，触发未跨档与跨档交替接管
          final targetHalf = round.isEven ? 115.0 : 52.0;
          await p1.moveTo(c - Offset(0, targetHalf));
          await p2.moveTo(c + Offset(0, targetHalf));
          await tester.pump(const Duration(milliseconds: 16));
          await p1.up();
          await p2.up();
          await tester.pump();
          await tester.pump(Duration(milliseconds: 25 + (round % 4) * 20));
        }

        await tester.pumpAndSettle();
        // 最终收口回 3 列（如果停在 2 或 4，验证原生列宽无漂移）
        final endCols = _gridColumns(tester);
        final expectedWidth = (392.0 - 32.0 - (endCols - 1) * 8.0) / endCols;
        final finalCard = _cardRect(tester, _pickCenterCardId(tester));
        expect((finalCard.width - expectedWidth).abs(), lessThan(0.8));
        if (endCols == 3) {
          expect((finalCard.width - native3Width).abs(), lessThan(0.5));
        }

        // 未误打开大图、未误进多选、立即响应单指滚动
        expect(find.byType(DetentPinchZoomStage<int>), findsOneWidget);
        expect(find.text('已选'), findsNothing);
        final beforeScroll = sc.offset;
        await tester.drag(
          find.byType(DetentPinchZoomStage<int>),
          const Offset(0, -120),
        );
        await tester.pumpAndSettle();
        expect(sc.offset, greaterThan(beforeScroll + 40.0));
        await tester.pump(const Duration(milliseconds: 900));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('4. Multi-device, chapter grid, and reduced-motion takeover matrix', () {
    testWidgets(
      'phone landscape, tablet portrait chapter grid, tablet landscape (LeftNavRail), and reduced motion preserve takeover continuity',
      (tester) async {
        final configs = <({
          String name,
          Size size,
          bool chapterByDay,
          bool disableAnimations,
          bool zoomInFirst,
        })>[
          (
            name: 'phone portrait chapter',
            size: const Size(392, 800),
            chapterByDay: true,
            disableAnimations: false,
            zoomInFirst: true,
          ),
          (
            name: 'phone landscape plain',
            size: const Size(800, 392),
            chapterByDay: false,
            disableAnimations: false,
            zoomInFirst: true,
          ),
          (
            name: 'tablet portrait chapter',
            size: const Size(768, 1024),
            chapterByDay: true,
            disableAnimations: false,
            zoomInFirst: false,
          ),
          (
            name: 'tablet landscape nav-rail',
            size: const Size(1200, 800),
            chapterByDay: false,
            disableAnimations: false,
            zoomInFirst: false,
          ),
          (
            name: 'reduced motion',
            size: const Size(392, 800),
            chapterByDay: false,
            disableAnimations: true,
            zoomInFirst: true,
          ),
        ];

        var ptr = 950;
        for (final cfg in configs) {
          await _pumpAlbumGrid(
            tester,
            size: cfg.size,
            chapterByDay: cfg.chapterByDay,
            disableAnimations: cfg.disableAnimations,
          );
          final stageRect = tester.getRect(
            find.byType(DetentPinchZoomStage<int>),
          );
          final id = _pickCenterCardId(tester);
          final c1 = Offset(
            stageRect.left + stageRect.width * 0.35,
            stageRect.top + stageRect.height * 0.30,
          );
          final c2 = Offset(
            stageRect.left + stageRect.width * 0.65,
            stageRect.top + stageRect.height * 0.72,
          );

          final initialCols = _gridColumns(tester);
          // A) 未跨档小幅拉动（保持原列数），松手 30ms 后跨区远距离接管
          final a = await tester.startGesture(
            c1 - const Offset(60, 0),
            pointer: ptr++,
          );
          final b = await tester.startGesture(
            c1 + const Offset(60, 0),
            pointer: ptr++,
          );
          await tester.pump();
          final double mildHalf = cfg.zoomInFirst ? 68.0 : 52.0;
          await a.moveTo(c1 - Offset(mildHalf, 0));
          await b.moveTo(c1 + Offset(mildHalf, 0));
          await tester.pump(const Duration(milliseconds: 16));
          expect(_gridColumns(tester), initialCols);
          await a.up();
          await b.up();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 30));

          final beforeTake = _cardRect(tester, id);
          final x = await tester.startGesture(
            c2 - const Offset(60, 0),
            pointer: ptr++,
          );
          final y = await tester.startGesture(
            c2 + const Offset(60, 0),
            pointer: ptr++,
          );
          await tester.pump();
          final afterTake = _cardRect(tester, id);
          expect(
            (afterTake.center - beforeTake.center).distance,
            lessThan(1.0),
            reason: '${cfg.name} 未跨档远距离换区接管落指跳变须 < 1px',
          );
          await x.moveBy(const Offset(0.2, 0.2));
          await y.moveBy(const Offset(0.2, 0.2));
          await tester.pump(const Duration(milliseconds: 16));
          final afterMicro = _cardRect(tester, id);
          expect(
            (afterMicro.center - afterTake.center).distance,
            lessThan(0.8),
            reason: '${cfg.name} 未跨档远距离接管首次微移不得反跳',
          );
          await x.up();
          await y.up();
          await tester.pumpAndSettle();

          // B) 跨档一档后半归位偏心点重新捏合并反向切回（验证各布局下新落点横纵 < 1px）
          final fId = _pickCenterCardId(tester);
          final fCenter = _cardRect(tester, fId).center;
          final p1 = await tester.startGesture(
            fCenter - const Offset(60, 0),
            pointer: ptr++,
          );
          final p2 = await tester.startGesture(
            fCenter + const Offset(60, 0),
            pointer: ptr++,
          );
          await tester.pump();
          final double switchHalf = cfg.zoomInFirst ? 84.0 : 38.0;
          await p1.moveTo(fCenter - Offset(switchHalf, 0));
          await p2.moveTo(fCenter + Offset(switchHalf, 0));
          await tester.pump(const Duration(milliseconds: 16));
          final switchedCols = _gridColumns(tester);
          expect(
            cfg.zoomInFirst
                ? switchedCols < initialCols
                : switchedCols > initialCols,
            isTrue,
            reason: '${cfg.name} 应先成功跨一档（initial=$initialCols, actual=$switchedCols）',
          );
          await p1.up();
          await p2.up();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 60));

          final preOff = _cardRect(tester, fId);
          final offGrab = Offset(
            preOff.left + preOff.width * 0.28,
            preOff.top + preOff.height * 0.24,
          );
          final q1 = await tester.startGesture(
            offGrab - const Offset(0, 55),
            pointer: ptr++,
          );
          final q2 = await tester.startGesture(
            offGrab + const Offset(0, 55),
            pointer: ptr++,
          );
          await tester.pump();
          final atOff = _cardRect(tester, fId);
          expect(
            (atOff.center - preOff.center).distance,
            lessThan(0.5),
            reason: '${cfg.name} 跨档偏心再捏落指不得跳变',
          );
          final fx = (offGrab.dx - atOff.left) / atOff.width;
          final fy = (offGrab.dy - atOff.top) / atOff.height;
          var backSwitched = false;
          for (var step = 1; step <= 420; step++) {
            final double dist = cfg.zoomInFirst
                ? (step < 20 ? 110.0 - step * 0.8 : 94.0 - (step - 20) * 0.08)
                : (step < 20 ? 110.0 + step * 1.4 : 138.0 + (step - 20) * 0.12);
            if (dist < 40.0 || dist > 260.0) break;
            final prevCols = _gridColumns(tester);
            final before = _cardRect(tester, fId);
            await q1.moveTo(offGrab - Offset(0, dist / 2));
            await q2.moveTo(offGrab + Offset(0, dist / 2));
            await tester.pump(const Duration(milliseconds: 16));
            final after = _cardRect(tester, fId);
            if (prevCols != _gridColumns(tester)) {
              backSwitched = true;
              if (!cfg.disableAnimations) {
                expect(
                  ((after.left + fx * after.width) -
                          (before.left + fx * before.width))
                      .abs(),
                  lessThan(1.0),
                  reason: '${cfg.name} 偏心点反向换列横向跳变须 < 1px',
                );
              }
              expect(
                ((after.top + fy * after.height) -
                        (before.top + fy * before.height))
                    .abs(),
                lessThan(1.0),
                reason: '${cfg.name} 偏心点反向换列纵向跳变须 < 1px',
              );
              break;
            }
          }
          expect(backSwitched, isTrue, reason: '${cfg.name} 须成功反向切回');
          await q1.up();
          await q2.up();
          await tester.pumpAndSettle();
          await tester.pump(const Duration(milliseconds: 900));
          expect(tester.takeException(), isNull);
        }
      },
    );
  });


  testWidgets(
    'G2: releasing a second different-row grab (p51) while _reflow and old row _rowSettle are active must not stop and snap the old focal row (p49)',
    (tester) async {
      await _pumpAlbumGrid(tester);
      final topFocus = _pickCenterCardId(tester, modulo: 3, remainder: 1);
      final topIdx = int.parse(topFocus.substring(1));
      final pA = 'p${topIdx + 4}';
      final pB = 'p${topIdx + 2}';
      final c = _cardRect(tester, topFocus).center;
      final d2 = _solveDistance(targetZ: 0.20, anchorIndex: 1.0);

      // t=0: 3->2 on p49, release -> _rowSettle (220ms) & _reflow (200ms) both running
      final a = await tester.startGesture(
        c - const Offset(90, 0),
        pointer: 200,
      );
      final b = await tester.startGesture(
        c + const Offset(90, 0),
        pointer: 201,
      );
      await tester.pump();
      await a.moveTo(c - Offset(d2 / 2, 0));
      await b.moveTo(c + Offset(d2 / 2, 0));
      await tester.pump(const Duration(milliseconds: 16));
      expect(_gridColumns(tester), 2);
      await a.up();
      await b.up();
      await tester.pump();
      await _pumpFrames(tester, 32);

      // S1 (t=32ms): grab p53 center, hold 48ms, release at t=80ms
      final cA = _cardRect(tester, pA).center;
      final x1 = await tester.startGesture(
        cA - const Offset(0, 45),
        pointer: 202,
      );
      final x2 = await tester.startGesture(
        cA + const Offset(0, 45),
        pointer: 203,
      );
      await tester.pump();
      await _pumpFrames(tester, 48);
      await x1.up();
      await x2.up();
      await tester.pump();
      await _pumpFrames(tester, 16);

      // S2 (t=96ms): grab p51 center, hold 48ms, release at t=144ms
      final cB = _cardRect(tester, pB).center;
      final g1 = await tester.startGesture(
        cB - const Offset(0, 45),
        pointer: 210,
      );
      final g2 = await tester.startGesture(
        cB + const Offset(0, 45),
        pointer: 211,
      );
      await tester.pump();
      await _pumpFrames(tester, 48);
      final oldBeforeRelease = _cardRect(tester, topFocus);
      await g1.up();
      await g2.up();
      await tester.pump();
      final oldAfterRelease = _cardRect(tester, topFocus);
      final jump = (oldAfterRelease.center - oldBeforeRelease.center).distance;
      await tester.pumpAndSettle();
      expect(jump, lessThan(1.0));
    },
  );

  testWidgets(
    'G3: grabbing back the still-settling old focal row after briefly releasing another row must freeze it and cross back < 1px',
    (tester) async {
      await _pumpAlbumGrid(tester);
      // t=0: 3->2 on p49 -> release
      // t=50ms: grab p53, hold 40ms, release at t=90ms (old row p49 still settling)
      // t=110ms: grab old focal photo p49 -> hold stationary 80ms -> cross back 2->3
      final ids = await _enterIndependentReturn(
        tester,
        firstWaitMs: 50,
        holdMs: 40,
        releaseWaitMs: 20,
        basePtr: 300,
      );
      final topBefore = _cardRect(tester, ids.topFocus);
      final grab = topBefore.center + const Offset(10, -20);
      final g1 = await tester.startGesture(
        grab - const Offset(0, 60),
        pointer: 310,
      );
      final g2 = await tester.startGesture(
        grab + const Offset(0, 60),
        pointer: 311,
      );
      await tester.pump();
      final atContact = _cardRect(tester, ids.topFocus);
      await _pumpFrames(tester, 80);
      final afterHold = _cardRect(tester, ids.topFocus);
      final holdDrift = (afterHold.center - atContact.center).distance;

      final fx = (grab.dx - afterHold.left) / afterHold.width;
      final fy = (grab.dy - afterHold.top) / afterHold.height;
      var dist = 120.0;
      var jumpX = -1.0;
      var jumpY = -1.0;
      for (var step = 0; step < 650; step++) {
        final prevCols = _gridColumns(tester);
        final bTop = _cardRect(tester, ids.topFocus);
        dist = dist > 96.0 ? dist - 1.5 : dist - 0.05;
        if (dist < 40.0) break;
        await g1.moveTo(grab - Offset(0, dist / 2));
        await g2.moveTo(grab + Offset(0, dist / 2));
        await tester.pump(const Duration(milliseconds: 16));
        if (_gridColumns(tester) != prevCols) {
          final aTop = _cardRect(tester, ids.topFocus);
          jumpX =
              ((aTop.left + fx * aTop.width) - (bTop.left + fx * bTop.width))
                  .abs();
          jumpY =
              ((aTop.top + fy * aTop.height) - (bTop.top + fy * bTop.height))
                  .abs();
          break;
        }
      }
      await g1.up();
      await g2.up();
      await tester.pumpAndSettle();
      expect(holdDrift, lessThan(1.0));
      expect(jumpX, inExclusiveRange(-0.001, 1.0));
      expect(jumpY, inExclusiveRange(-0.001, 1.0));
    },
  );

  for (final held in [false, true]) {
    testWidgets(
      'edit while a returning tile is held=$held preserves motion and finishes',
      (tester) async {
        final env = await _pumpAlbumGrid(tester);
        final ids = await _enterIndependentReturn(
          tester,
          holdMs: held ? 400 : 300,
        );
        final center = _cardRect(tester, ids.secondId).center;
        final a = held
            ? await tester.startGesture(
                center - const Offset(0, 50),
                pointer: 150,
              )
            : null;
        final b = held
            ? await tester.startGesture(
                center + const Offset(0, 50),
                pointer: 151,
              )
            : null;
        await tester.pump();
        final before = _cardRect(tester, ids.secondId).center;
        env.library.addPhotoItemsToAlbum(env.album.albumId, [
          env.album.photos.first.copyWith(id: 'new_photo'),
        ]);
        await tester.pump();
        expect(
          (_cardRect(tester, ids.secondId).center - before).distance,
          lessThan(1.0),
        );
        await a?.up();
        await b?.up();
        await tester.pumpAndSettle();
        expect(
          _cardRect(tester, ids.secondId).top,
          closeTo(_cardRect(tester, ids.siblingId).top, 0.5),
        );
      },
    );
  }
  for (final holdMs in [60, 400]) {
    testWidgets('outgoing tiles stay continuous after a $holdMs ms hold', (
      tester,
    ) async {
      await _pumpAlbumGrid(tester);
      final firstId = _pickCenterCardId(tester, modulo: 3, remainder: 1);
      final firstIndex = int.parse(firstId.substring(1));
      final secondIndex = firstIndex + 4;
      final secondId = 'p$secondIndex';
      final siblingId =
          'p${secondIndex.isEven ? secondIndex + 1 : secondIndex - 1}';
      var pointer = 1000;

      Future<(TestGesture, TestGesture)> grab(
        Offset center,
        Offset halfSpan,
      ) async {
        final first = await tester.startGesture(
          center - halfSpan,
          pointer: pointer++,
        );
        final second = await tester.startGesture(
          center + halfSpan,
          pointer: pointer++,
        );
        await tester.pump();
        return (first, second);
      }

      Future<void> pumpFrames(int remainingMs) async {
        while (remainingMs > 0) {
          final elapsedMs = math.min(remainingMs, 16);
          await tester.pump(Duration(milliseconds: elapsedMs));
          remainingMs -= elapsedMs;
        }
      }

      final firstCenter = _cardRect(tester, firstId).center;
      final (firstA, firstB) = await grab(firstCenter, const Offset(90, 0));
      final halfSpan = _solveDistance(targetZ: 0.20, anchorIndex: 1.0) / 2;
      await firstA.moveTo(firstCenter - Offset(halfSpan, 0));
      await firstB.moveTo(firstCenter + Offset(halfSpan, 0));
      await pumpFrames(16);
      expect(_gridColumns(tester), 2);
      await firstA.up();
      await firstB.up();
      await tester.pump();
      await pumpFrames(50);

      final secondBefore = _cardRect(tester, secondId).center;
      final (secondA, secondB) = await grab(
        secondBefore + const Offset(20, -30),
        const Offset(70, 0),
      );
      expect(
        (_cardRect(tester, secondId).center - secondBefore).distance,
        lessThan(1.0),
      );
      await pumpFrames(holdMs);

      final firstBeforeRelease = _cardRect(tester, firstId).center;
      await secondA.up();
      await secondB.up();
      await tester.pump();
      expect(
        (_cardRect(tester, firstId).center - firstBeforeRelease).distance,
        lessThan(1.0),
        reason: 'Releasing a different row must preserve the earlier tile position.',
      );
      await pumpFrames(60);

      final secondBeforeSibling = _cardRect(tester, secondId).center;
      final (thirdA, thirdB) = await grab(
        _cardRect(tester, siblingId).center - const Offset(0, 30),
        const Offset(0, 45),
      );
      expect(
        (_cardRect(tester, secondId).center - secondBeforeSibling).distance,
        lessThan(1.0),
        reason: 'Grabbing a sibling must preserve the outgoing tile position.',
      );
      await thirdA.cancel();
      await thirdB.cancel();
      await tester.pump();

      // Interrupt the same return repeatedly before allowing it to finish.
      if (holdMs == 400) {
        for (var i = 0; i < 8; i++) {
          await pumpFrames(32);
          final before = _cardRect(tester, secondId).center;
          final (a, b) = await grab(
            before - const Offset(0, 25),
            const Offset(0, 40),
          );
          await pumpFrames(32);
          expect(
            (_cardRect(tester, secondId).center - before).distance,
            lessThan(1),
          );
          await a.up();
          await b.up();
          await tester.pump();
        }
      }
      await tester.pumpAndSettle();

      expect(_gridColumns(tester), 2);
      for (final id in [firstId, secondId, siblingId]) {
        final column = int.parse(id.substring(1)) % 2;
        final rect = _cardRect(tester, id);
        expect(rect.left, closeTo(16.0 + column * 184.0, 0.5), reason: id);
        expect(rect.width, closeTo(176.0, 0.5), reason: id);
      }
      expect(
        _cardRect(tester, secondId).top,
        closeTo(_cardRect(tester, siblingId).top, 0.5),
      );
      expect(tester.takeException(), isNull);
    });
  }
}
