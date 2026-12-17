import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_order_helper.dart';
import 'package:flutter_test/flutter_test.dart';

AlbumModel album(PhotoItem photo) => AlbumModel(
  albumId: 'a', title: '', date: '', subtitle: '', coupleLabel: '',
  coverPhotoId: photo.id, closingLine: '', photos: [photo],
);

PhotoItem photo({required String date, required int timestamp, int? offset}) => PhotoItem(
  id: 'p', assetPath: '/photo.jpg', timeLabel: '00:15', caption: '',
  aspectHint: 'portrait', dateLabel: date, takenAtMs: timestamp,
  capturedUtcOffsetMinutes: offset,
);

void main() {
  test('uses the displayed capture year for midnight across time zones', () {
    final epoch = DateTime.utc(2025, 12, 31, 16, 15).millisecondsSinceEpoch;
    expect(AlbumOrderHelper.resolveCapturedYear(album(photo(date: '2026.01.01', timestamp: epoch, offset: 480))), 2026);
  });

  test('uses a capture offset when the date label is unavailable', () {
    final epoch = DateTime.utc(2025, 12, 31, 16, 15).millisecondsSinceEpoch;
    expect(AlbumOrderHelper.resolveCapturedYear(album(photo(date: '', timestamp: epoch, offset: 480))), 2026);
  });
}
