import 'dart:ui';

import '../models/album_model.dart';

/// A concrete PhotoItem member takes precedence when the storage schema lands.
extension LegacyCaptureOffset on PhotoItem {
  int? get capturedUtcOffsetMinutes => null;
}

abstract final class CrossTimezoneFormatter {
  static final _cache =
      <(String, String, String, int, int?, int, bool), String>{};
  static final _date = RegExp(r'^(\d{4})([./-])(\d{1,2})\2(\d{1,2})$');
  static final _time = RegExp(r'^(\d{1,2}):(\d{2})$');

  static bool _validOffset(int minutes) =>
      minutes >= -720 && minutes <= 840 && minutes % 15 == 0;

  static int? epoch(PhotoItem photo) {
    final ms = photo.takenAtMs ?? photo.capturedAtEpochMs;
    return ms != null && ms > 0 && ms <= 8640000000000000 ? ms : null;
  }

  static DateTime? wallClock(PhotoItem photo) {
    final d = _date.firstMatch(photo.dateLabel.trim());
    final t = _time.firstMatch(photo.timeLabel.trim());
    if (d == null || t == null) return null;
    final year = int.parse(d[1]!);
    final month = int.parse(d[3]!);
    final day = int.parse(d[4]!);
    final hour = int.parse(t[1]!);
    final minute = int.parse(t[2]!);
    final value = DateTime.utc(year, month, day, hour, minute);
    if (value.year != year ||
        value.month != month ||
        value.day != day ||
        hour > 23 ||
        minute > 59) {
      return null;
    }
    return value;
  }

  static int? captureOffset(PhotoItem photo, {int? capturedUtcOffsetMinutes}) {
    final explicit = capturedUtcOffsetMinutes ?? photo.capturedUtcOffsetMinutes;
    if (explicit != null) return _validOffset(explicit) ? explicit : null;
    final ms = epoch(photo);
    if (ms == null || (photo.takenAtMs ?? 0) <= 0) return null;
    final wall = wallClock(photo);
    if (wall == null) return null;
    // Labels have minute precision. Discard sub-minute EXIF fractions only.
    final minutes = wall.millisecondsSinceEpoch ~/ 60000 - ms ~/ 60000;
    return _validOffset(minutes) ? minutes : null;
  }

  static String clock(DateTime dt) =>
      "${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}";

  static String format(
    PhotoItem photo, {
    Duration? localOffset,
    int? capturedUtcOffsetMinutes,
    Locale? locale,
  }) {
    final original = photo.timeLabel.trim();
    final ms = epoch(photo);
    if (ms == null || original.isEmpty) return original;
    final local =
        (localOffset ?? DateTime.fromMillisecondsSinceEpoch(ms).timeZoneOffset)
            .inMinutes;
    final language = locale ?? PlatformDispatcher.instance.locale;
    final traditional =
        language.languageCode == 'zh' &&
        (language.scriptCode == 'Hant' ||
            (language.scriptCode == null &&
                const {'TW', 'HK', 'MO'}.contains(language.countryCode)));
    final explicit = capturedUtcOffsetMinutes ?? photo.capturedUtcOffsetMinutes;
    if (explicit == null && (photo.takenAtMs ?? 0) <= 0) return original;
    final key = (
      photo.id,
      photo.dateLabel,
      photo.timeLabel,
      ms,
      explicit,
      local,
      traditional,
    );
    final hit = _cache.remove(key);
    if (hit != null) return _cache[key] = hit;
    final offset = captureOffset(photo, capturedUtcOffsetMinutes: explicit);
    var result = original;
    if (offset != null && offset != local && _validOffset(local)) {
      final wall = wallClock(photo);
      // Contradictory labels can be left by an older manual edit.
      if (wall != null &&
          wall.millisecondsSinceEpoch ~/ 60000 == ms ~/ 60000 + offset) {
        final target = wall.add(Duration(minutes: local - offset));
        final days = DateTime.utc(
          target.year,
          target.month,
          target.day,
        ).difference(DateTime.utc(wall.year, wall.month, wall.day)).inDays;
        final prefix = switch (days) {
          -2 => '前两日 ',
          -1 => '前日 ',
          1 => '次日 ',
          2 => '后日 ',
          _ => '',
        };
        final day = traditional
            ? prefix.replaceAll('两', '兩').replaceAll('后', '後')
            : prefix;
        result =
            "${traditional ? '當地' : '当地'} ${clock(wall)} · ${traditional ? '本機' : '本机'} $day${clock(target)}";
      }
    }
    if (_cache.length >= 128) _cache.remove(_cache.keys.first);
    return _cache[key] = result;
  }
}
