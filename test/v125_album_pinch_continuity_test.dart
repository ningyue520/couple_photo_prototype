import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/widgets/detent_pinch_zoom_stage.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

void main() {
  for (final size in [
    const Size(392, 800),
    const Size(800, 392),
    const Size(800, 1100),
    const Size(1200, 800),
  ]) {
    testWidgets('album pinch keeps painted cell width continuous at $size', (
      tester,
    ) async {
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
          32,
          (i) => PhotoItem(
            id: 'p$i',
            assetPath: path,
            timeLabel: '12:00',
            caption: '',
            dateLabel: '2026.12.03',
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
      final grid = find.byType(SliverGrid).first;
      int columns() =>
          (tester.widget<SliverGrid>(grid).gridDelegate
                  as SliverGridDelegateWithFixedCrossAxisCount)
              .crossAxisCount;
      double width() {
        final child = tester.renderObject<RenderSliverGrid>(grid).firstChild!;
        return (child.localToGlobal(Offset(child.size.width, 0)) -
                child.localToGlobal(Offset.zero))
            .distance;
      }

      final startCols = columns();
      final startWidth = width();
      final min = size.width < 600 ? 2 : (size.width == 1200 ? 4 : 3);
      final center = tester.getCenter(find.byType(DetentPinchZoomStage<int>));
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

      for (final dir in [-1, 1]) {
        if (startCols + dir < min || startCols + dir > min + 2) continue;
        final edge = startCols - min + dir * 0.62;
        final before = await move(edge - dir * 0.0001);
        expect(columns(), startCols);
        final after = await move(edge + dir * 0.0001);
        expect(columns(), startCols + dir);
        expect(after, closeTo(before, 1));
        final reverse = edge - dir * 0.24;
        final returning = await move(reverse + dir * 0.0001);
        expect(columns(), startCols + dir);
        expect(await move(reverse - dir * 0.0001), closeTo(returning, 1));
        expect(columns(), startCols);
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
      await tester.pumpAndSettle();
      expect(columns(), cancel ? startCols : target);
      final native = tester.renderObject<RenderSliverGrid>(grid).firstChild!;
      expect(width(), closeTo(cancel ? startWidth : native.size.width, 0.01));
    });
  }
}
