import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/widgets/detent_pinch_zoom_stage.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

void main() {
  for (final anchored in [false, true]) {
    testAlbumPinch(anchored);
  }
}

void testAlbumPinch(bool anchored) {
  for (final size in [
    const Size(392, 800),
    const Size(800, 392),
    const Size(800, 1100),
    const Size(1200, 800),
  ]) {
    testWidgets('album pinch continuity $size focus=$anchored', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final library = AlbumLibraryStore();
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      final path = (await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('album_pinch_');
        addTearDown(() => dir.delete(recursive: true));
        return writeTempTestPhoto(dir);
      }))!;
      final album = AlbumModel(
        albumId: 'pinch',
        title: 'Album',
        date: '2026.12.03',
        subtitle: '',
        coupleLabel: 'A & B',
        coverPhotoId: 'p0',
        closingLine: '',
        chapterByDayEnabled: size.width == 800,
        photos: List.generate(
          anchored ? 120 : 32,
          (i) => PhotoItem(
            id: 'p$i',
            assetPath: path,
            timeLabel: '12:00',
            caption: '',
            dateLabel: anchored ? '2026.12.0${1 + i ~/ 25}' : '2026.12.03',
            aspectHint: 'portrait',
          ),
        ),
      );
      await tester.runAsync(() => library.load(initialSeedAlbum: album));
      await tester.pumpWidget(
        MaterialApp(
          home: AlbumPage(
            albumId: album.albumId,
            libraryStore: library,
            interactionStore: interactions,
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('网格').first);
      await tester.pumpAndSettle();
      final controller = tester
          .widgetList<CustomScrollView>(find.byType(CustomScrollView))
          .firstWhere(
            (v) =>
                v.controller?.hasClients == true &&
                v.controller!.position.maxScrollExtent > 500,
          )
          .controller!;
      if (anchored) {
        controller.jumpTo(controller.position.maxScrollExtent * 0.45);
        await tester.pumpAndSettle();
      }
      RenderSliverGrid activeGrid() => find
          .bySubtype<SliverGrid>()
          .evaluate()
          .map((e) => e.renderObject as RenderSliverGrid)
          .firstWhere((g) => g.firstChild != null);
      final gridFinder = find.bySubtype<SliverGrid>().first;
      int columns() =>
          (tester.widget<SliverGrid>(gridFinder).gridDelegate
                  as SliverGridDelegateWithFixedCrossAxisCount)
              .crossAxisCount;
      double width() {
        final child = activeGrid().firstChild!;
        return (child.localToGlobal(Offset(child.size.width, 0)) -
                child.localToGlobal(Offset.zero))
            .distance;
      }

      final header = find.text('网格').first;
      final headerCenter = tester.getCenter(header);
      final startCols = columns();
      final startWidth = width();
      final min = size.width < 600 ? 2 : (size.width == 1200 ? 4 : 3);
      var center = tester.getCenter(find.byType(DetentPinchZoomStage<int>));
      String? id;
      Offset point(String id) {
        final card = find.byWidgetPredicate(
          (w) => w is GalleryPhotoCard && w.photo.id == id,
        );
        final box = tester.renderObject<RenderBox>(card);
        return box.localToGlobal(
          Offset(box.size.width * .4, box.size.height * .55),
        );
      }

      if (anchored) {
        final ids = tester
            .widgetList<GalleryPhotoCard>(find.byType(GalleryPhotoCard))
            .map((c) => c.photo.id)
            .toList();
        ids.sort(
          (a, b) => (point(a) - center).distance.compareTo(
            (point(b) - center).distance,
          ),
        );
        id = ids.first;
        center = point(id);
      }
      State imageState(String key) => tester.state(
        find
            .descendant(
              of: find.byWidgetPredicate(
                (w) => w is GalleryPhotoCard && w.photo.id == key,
              ),
              matching: find.byType(Image),
            )
            .first,
      );
      void checkFocalPaintOrder(String key) {
        // Other chapters may paint after the focal grid.
        final layers = tester.layers;
        final orders = <RenderSliverGrid, Map<String, int>>{};
        for (final element in find.byType(GalleryPhotoCard).evaluate()) {
          RenderObject node = element.renderObject!;
          ContainerLayer? layer;
          while (node is! RenderSliverGrid) {
            if (node.isRepaintBoundary) layer = node.debugLayer;
            node = node.parent!;
          }
          if (layer == null) continue;
          final order = layers.indexOf(layer);
          if (order < 0) continue;
          final photo = (element.widget as GalleryPhotoCard).photo;
          (orders[node] ??= {})[photo.id] = order;
        }
        final grid = orders.values.singleWhere((o) => o.containsKey(key));
        expect(grid.length, greaterThan(1));
        for (final entry in grid.entries) {
          if (entry.key == key) continue;
          expect(
            entry.value,
            lessThan(grid[key]!),
            reason: 'focal tile must paint last',
          );
        }
      }

      final image = id == null ? null : imageState(id);
      final a = await tester.startGesture(
        center - const Offset(90, 0),
        pointer: 1,
      );
      final b = await tester.startGesture(
        center + const Offset(90, 0),
        pointer: 2,
      );
      Future<double> move(double index) async {
        var lo = 30.0;
        var hi = 360.0;
        for (var i = 0; i < 24; i++) {
          final mid = (lo + hi) / 2;
          final z = DetentPinchMath.computeContinuousIndex(
            anchorIndex: (startCols - min).toDouble(),
            startDistance: 180,
            currentDistance: mid,
            maxIndex: 2,
            referenceSpanPx: size.shortestSide >= 600 ? 360 : 180,
            directTracking: true,
          );
          if (z > index) {
            lo = mid;
          } else {
            hi = mid;
          }
        }
        await a.moveTo(center - Offset(lo / 2, 0));
        await b.moveTo(center + Offset(lo / 2, 0));
        await tester.pump(const Duration(milliseconds: 16));
        return width();
      }

      Map<String, Offset> neighbours({bool nearbyOnly = true}) {
        if (id == null) return {};
        final result = <String, Offset>{};
        for (final element in find.byType(GalleryPhotoCard).evaluate()) {
          final key = (element.widget as GalleryPhotoCard).photo.id;
          final box = element.renderObject as RenderBox;
          final pos = box.localToGlobal(box.size.center(Offset.zero));
          if (key != id &&
              (!nearbyOnly ||
                  ((pos - center).distance < startWidth * 2.2 &&
                      (Offset.zero & size).contains(pos)))) {
            result[key] = pos;
          }
        }
        return result;
      }

      void checkContinuity(Map<String, Offset> old) {
        if (id == null) return;
        final now = neighbours(nearbyOnly: false);
        final shared = old.keys.where(now.containsKey);
        expect(shared, isNotEmpty);
        for (final key in shared) {
          expect(
            (now[key]! - old[key]!).distance,
            lessThan(1),
            reason: 'neighbour drift $key',
          );
        }
      }

      for (final dir in [-1, 1]) {
        if (startCols + dir < min || startCols + dir > min + 2) continue;
        final edge = startCols - min + dir * 0.62;
        final before = await move(edge - dir * 0.0001);
        expect(columns(), startCols);
        if (id != null) expect((point(id) - center).distance, lessThan(1));
        final previous = neighbours();
        final after = await move(edge + dir * 0.0001);
        checkContinuity(previous);
        expect(columns(), startCols + dir);
        if (id != null) expect((point(id) - center).distance, lessThan(1));
        if (id != null) {
          expect(imageState(id), same(image));
          checkFocalPaintOrder(id);
        }
        expect(after, closeTo(before, 1));
        if (anchored) {
          expect(
            (tester.getCenter(header) - headerCenter).distance,
            lessThan(1),
          );
        }
        await tester.pump(const Duration(milliseconds: 16));
        final stage = find.byType(DetentPinchZoomStage<int>);
        final veils = find.descendant(
          of: stage,
          matching: find.byWidgetPredicate(
            (w) => w is ColoredBox && w.color.a > 0 && w.color.a < .3,
          ),
        );
        for (final veil in veils.evaluate()) {
          final box = veil.renderObject as RenderBox;
          expect(
            box.size,
            isNot(tester.getSize(stage)),
            reason: 'Full-stage flash',
          );
        }
        final dial = find.byKey(const Key('detent_pinch_dial_overlay'));
        final label = find.descendant(
          of: dial,
          matching: find.text('${columns()}列'),
        );
        expect(tester.widget<Text>(label).style!.fontWeight, FontWeight.w600);
        await tester.pump(const Duration(milliseconds: 64));
        if (anchored) {
          final mid = neighbours(nearbyOnly: false);
          await tester.pump(const Duration(milliseconds: 32));
          final later = neighbours(nearbyOnly: false);
          expect(
            previous.keys.where(mid.containsKey).where(later.containsKey).any((
              key,
            ) {
              final start = previous[key]!;
              final distance = (mid[key]! - start).distance;
              return distance > 0.1 &&
                  (later[key]! - start).distance > distance;
            }),
            isTrue,
            reason: 'neighbours must keep moving before release',
          );
        }
        final reverse = edge - dir * 0.24;
        final returning = await move(reverse + dir * 0.0001);
        expect(columns(), startCols + dir);
        final reversing = neighbours();
        expect(await move(reverse - dir * 0.0001), closeTo(returning, 1));
        checkContinuity(reversing);
        expect(columns(), startCols);
        if (id != null) expect((point(id) - center).distance, lessThan(1));
      }
      final cancel = size.width == 800;
      final target = startCols == min ? min + 1 : startCols - 1;
      if (cancel) {
        await a.cancel();
      } else {
        await move((target - min).toDouble());
        await a.up();
      }
      await b.up();
      if (id != null && !cancel) {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        checkFocalPaintOrder(id);
        final held = point(id);
        final left = await tester.startGesture(
          held - const Offset(60, 0),
          pointer: 3,
        );
        final right = await tester.startGesture(
          held + const Offset(60, 0),
          pointer: 4,
        );
        await tester.pump();
        expect(
          (point(id) - held).distance,
          lessThan(1),
          reason: 'regrab drift',
        );
        await left.cancel();
        await right.up();
      }
      await tester.pumpAndSettle();
      expect(columns(), cancel ? startCols : target);
      final native = activeGrid().firstChild!;
      expect(width(), closeTo(cancel ? startWidth : native.size.width, 0.01));
      if (id != null) {
        expect(point(id).dy, closeTo(center.dy, 1));
        final old = controller.offset;
        await tester.drag(
          find.byType(DetentPinchZoomStage<int>),
          const Offset(0, -80),
        );
        await tester.pumpAndSettle();
        expect(controller.offset, greaterThan(old));
      }
    });
  }
}
