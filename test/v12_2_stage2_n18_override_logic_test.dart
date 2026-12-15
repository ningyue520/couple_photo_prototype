import 'package:couple_photo_prototype/data/offline_geo_catalog.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/library_query_selector.dart';
import 'package:couple_photo_prototype/widgets/viewer_exif_darkroom_sheet.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/utils/photo_metadata_override_helper.dart';
import 'package:couple_photo_prototype/widgets/photo_date_city_edit_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

PhotoItem photo(int i, int? ms) => PhotoItem(
  id: 'p$i',
  assetPath: '/photos/$i.jpg',
  motionVideoPath: '/photos/$i.mp4',
  sha256: 'ab' * 32,
  caption: 'caption',
  aspectHint: 'portrait',
  dateLabel: ms == null ? '' : '2024.01.31',
  timeLabel: ms == null ? '' : '21:15',
  location: '',
  takenAtMs: ms,
  takenTimeSource: ms == null ? null : 'exif',
);

void main() {
  final anchor = DateTime.utc(
    2024,
    2,
    1,
    2,
    15,
    14,
    987,
  ).millisecondsSinceEpoch;
  final apply = PhotoMetadataOverrideHelper.apply;
  final city = OfflineGeoCatalog.searchCities('杭州').first;
  final move = PhotoDateCityEdit(
    day: DateTime(2026, 3, 1),
    shift: true,
    city: city,
  );
  test('100 photos retain exact intervals and media identity', () {
    final photos = List.generate(100, (i) => photo(i, anchor + i * i * 11239));
    final before = photos.map((p) => p.toJson()).toList();
    final items = photos.map(PhotoMetadataOverride.fromPhoto).toList();
    final moved = apply(items, move);
    expect(moved.first.date.dateLabel, '2026.03.01');
    expect(moved.first.date.timeLabel, '21:15');
    for (var i = 0; i < 100; i++) {
      final item = moved[i];
      expect(item.id, photos[i].id);
      expect(item.date.takenAtMs! - moved.first.date.takenAtMs!, i * i * 11239);
      final p = photos[i].copyWith(
        dateLabel: item.date.dateLabel,
        timeLabel: item.date.timeLabel,
        takenAtMs: item.date.takenAtMs,
        location: item.city.location,
        resolvedCity: item.city.resolvedCity,
        resolvedProvince: item.city.resolvedProvince,
      );
      expect(
        (p.sha256, p.assetPath, p.motionVideoPath),
        (
          before[i]['sha256'],
          before[i]['assetPath'],
          before[i]['motionVideoPath'],
        ),
      );
    }
    expect(photos.map((p) => p.toJson()), before);
  });
  test('missing EXIF keeps selection order and stable target-day ordering', () {
    final items = [
      photo(0, null),
      photo(1, anchor),
      photo(2, null),
      photo(3, anchor + 86400005),
    ].map(PhotoMetadataOverride.fromPhoto).toList();
    final moved = apply(items, move);
    expect(moved.map((i) => i.id), items.map((i) => i.id));
    expect(moved[0].date.dateLabel, '2026.03.01');
    expect(moved[2].date.takenAtMs, greaterThan(moved[0].date.takenAtMs!));
    expect(moved[3].date.takenAtMs! - moved[1].date.takenAtMs!, 86400005);
    expect(
      apply(
        items,
        PhotoDateCityEdit(day: move.day),
      ).map((p) => p.date.dateLabel),
      everyElement('2026.03.01'),
    );
  });
  test(
    'independent first originals survive repeated edits and null restoration',
    () {
      for (final p in [photo(0, null), photo(1, anchor)]) {
        final original = PhotoMetadataOverride.fromPhoto(p);
        final cityOnly = apply([
          original,
        ], PhotoDateCityEdit(city: city)).single;
        expect(cityOnly.originalDate, isNull);
        expect(cityOnly.city.resolvedCity, '杭州');
        expect(cityOnly.city.resolvedProvince, city.province);
        final first = apply([cityOnly], move);
        final second = apply(
          first,
          PhotoDateCityEdit(
            day: DateTime(2027),
            city: OfflineGeoCatalog.searchCities('北京').first,
          ),
        ).single;
        expect(second.originalDate, original.date);
        expect(second.originalCity, original.city);
        final restored = apply([
          second,
        ], const PhotoDateCityEdit.restore()).single;
        expect(restored.date, original.date);
        expect(restored.city, original.city);
        expect(restored.originalCity, isNull);
        expect(restored.originalDate, isNull);
      }
    },
  );
  testWidgets('darkroom date and location open the shared editor and refresh', (
    tester,
  ) async {
    final p = photo(1, anchor);
    final album = AlbumModel(
      albumId: 'a',
      title: 'album',
      date: '',
      subtitle: '',
      coupleLabel: '',
      coverPhotoId: p.id,
      closingLine: '',
      photos: [p],
    );
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.buildTheme(),
        home: Scaffold(
          body: ViewerExifDarkroomSheet(
            entry: LibraryPhotoEntry(album: album, photo: p),
            theme: AdaptivePhotoTheme.fromPhoto(p),
            onApplyDateCity: (photos, edit) async {
              expect(edit.restore, isTrue);
              expect(photos.single.id, p.id);
              calls++;
              return [
                p.copyWith(
                  location: '杭州',
                  dateLabel: '2023.05.06',
                  timeLabel: '09:00',
                ),
              ];
            },
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('darkroom_taken_at_text')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复原始日期与位置'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('2023.05.06 09:00'), findsOneWidget);
    expect(find.text('杭州'), findsOneWidget);
    await tester.tap(find.text('离线地名'));
    await tester.pumpAndSettle();
    expect(find.text('恢复原始日期与位置'), findsOneWidget);
  });
  testWidgets('offline city selection submits once, failed save allows retry', (
    tester,
  ) async {
    final p = photo(1, anchor);
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.buildTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () {
                showPhotoDateCityEditSheet(
                  context,
                  theme: AdaptivePhotoTheme.fromPhoto(p),
                  photos: [
                    p,
                    p.copyWith(id: 'second'),
                  ],
                  onApply: (photos, edit) async {
                    calls++;
                    expect(photos.length, 2);
                    expect(edit.city?.name, '杭州');
                    expect(edit.shift, isTrue);
                    if (calls == 1) throw StateError('frozen');
                    return photos;
                  },
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('按原间隔平移'));
    await tester.enterText(find.byType(TextField), '杭州');
    await tester.pumpAndSettle();
    await tester.tap(find.text(city.displayLabel).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('保存失败，请重试'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('保存'), findsNothing);
  });
}
