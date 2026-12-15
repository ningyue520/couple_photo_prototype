import '../data/offline_geo_catalog.dart';
import '../models/album_model.dart';
import 'cross_timezone_formatter.dart';

typedef CaptureDate = ({
  String dateLabel,
  String timeLabel,
  int? takenAtMs,
  String? takenTimeSource,
});
typedef CaptureCity = ({
  String location,
  String? resolvedCity,
  String? resolvedProvince,
});

/// Persist these two snapshots independently, including explicit null fields.
class PhotoMetadataOverride {
  const PhotoMetadataOverride({
    required this.id,
    required this.date,
    required this.city,
    this.capturedAtEpochMs,
    this.originalDate,
    this.originalCity,
    this.capturedUtcOffsetMinutes,
  });

  factory PhotoMetadataOverride.fromPhoto(
    PhotoItem photo, {
    CaptureDate? originalDate,
    CaptureCity? originalCity,
  }) => PhotoMetadataOverride(
    id: photo.id,
    date: (
      dateLabel: photo.dateLabel,
      timeLabel: photo.timeLabel,
      takenAtMs: photo.takenAtMs,
      takenTimeSource: photo.takenTimeSource,
    ),
    city: (
      location: photo.location,
      resolvedCity: photo.resolvedCity,
      resolvedProvince: photo.resolvedProvince,
    ),
    originalDate: originalDate,
    originalCity: originalCity,
    capturedUtcOffsetMinutes: CrossTimezoneFormatter.captureOffset(photo),
    capturedAtEpochMs: photo.capturedAtEpochMs,
  );

  final String id;
  final CaptureDate date;
  final CaptureCity city;
  final CaptureDate? originalDate;
  final CaptureCity? originalCity;
  final int? capturedUtcOffsetMinutes;
  final int? capturedAtEpochMs;
  int? get _epoch {
    final ms = date.takenAtMs ?? capturedAtEpochMs;
    return ms != null && ms > 0 && ms <= 8640000000000000 ? ms : null;
  }
}

class PhotoDateCityEdit {
  const PhotoDateCityEdit({this.day, this.shift = false, this.city})
    : restore = false;
  const PhotoDateCityEdit.restore()
    : restore = true,
      day = null,
      shift = false,
      city = null;
  final DateTime? day;
  final bool shift;
  final OfflineGeoCity? city;
  final bool restore;
}

abstract final class PhotoMetadataOverrideHelper {
  /// First dated selection anchors the shift. UTC arithmetic here represents
  /// civil dates, so a DST transition cannot change the interval between shots.
  static List<PhotoMetadataOverride> apply(
    List<PhotoMetadataOverride> items,
    PhotoDateCityEdit edit,
  ) {
    final day = edit.day;
    final target = day == null
        ? null
        : DateTime.utc(day.year, day.month, day.day);
    final city = edit.city;
    int? delta;
    var missing = 0;
    CaptureDate changedDate(PhotoMetadataOverride item, DateTime target) {
      final ms = item._epoch;
      final sourceOffset = item.capturedUtcOffsetMinutes;
      final offset = Duration(minutes: sourceOffset ?? 0);
      late final int nextMs;
      late final DateTime wall;
      if (ms == null) {
        wall = DateTime(
          target.year,
          target.month,
          target.day,
          0,
          0,
          0,
          missing++,
        );
        nextMs = wall.millisecondsSinceEpoch;
      } else {
        final current = DateTime.fromMillisecondsSinceEpoch(
          ms,
          isUtc: sourceOffset != null,
        ).add(offset);
        final desired = sourceOffset == null
            ? DateTime(
                target.year,
                target.month,
                target.day,
                current.hour,
                current.minute,
                current.second,
                current.millisecond,
              )
            : DateTime.utc(
                target.year,
                target.month,
                target.day,
                current.hour,
                current.minute,
                current.second,
                current.millisecond,
              );
        final shift = desired.difference(current).inMilliseconds;
        delta ??= shift;
        nextMs = ms + (edit.shift ? delta! : shift);
        wall = DateTime.fromMillisecondsSinceEpoch(
          nextMs,
          isUtc: sourceOffset != null,
        ).add(offset);
      }
      String pad(int n) => n.toString().padLeft(2, '0');
      return (
        dateLabel:
            "${wall.year.toString().padLeft(4, '0')}.${pad(wall.month)}.${pad(wall.day)}",
        // Never manufacture evidence of a capture zone from a device fallback.
        timeLabel: ms == null || sourceOffset == null
            ? item.date.timeLabel
            : CrossTimezoneFormatter.clock(wall),
        takenAtMs: nextMs,
        takenTimeSource: 'manual',
      );
    }

    return [
      for (final item in items)
        PhotoMetadataOverride(
          id: item.id,
          capturedAtEpochMs: item.capturedAtEpochMs,
          capturedUtcOffsetMinutes: item.capturedUtcOffsetMinutes,
          date: edit.restore
              ? item.originalDate ?? item.date
              : target == null
              ? item.date
              : changedDate(item, target),
          originalDate: edit.restore
              ? null
              : item.originalDate ?? (target == null ? null : item.date),
          city: edit.restore
              ? item.originalCity ?? item.city
              : city == null
              ? item.city
              : (
                  location: city.name,
                  resolvedCity: city.name,
                  resolvedProvince: city.displayRegion,
                ),
          originalCity: edit.restore
              ? null
              : item.originalCity ?? (city == null ? null : item.city),
        ),
    ];
  }
}
