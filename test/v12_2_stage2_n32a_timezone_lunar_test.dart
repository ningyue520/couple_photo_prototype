import 'dart:ui';

import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/utils/cross_timezone_formatter.dart';
import 'package:couple_photo_prototype/utils/lunar_calendar.dart';
import 'package:couple_photo_prototype/utils/photo_metadata_override_helper.dart';
import 'package:flutter_test/flutter_test.dart';

PhotoItem shot(String date, String clock, DateTime? instant) => PhotoItem(
  id: 'p',
  assetPath: 'photo.jpg',
  dateLabel: date,
  timeLabel: clock,
  takenAtMs: instant?.millisecondsSinceEpoch,
  caption: '',
  aspectHint: 'portrait',
);

void main() {
  final format = CrossTimezoneFormatter.format;
  final ny = shot('2024.01.31', '21:15', DateTime.utc(2024, 2, 1, 2, 15, 43));
  const east = Duration(hours: 8);
  const west = Duration(hours: -5);
  test('date rollover and midnight preserve the source clock', () {
    expect(format(ny, localOffset: east), '当地 21:15 · 本机 次日 10:15');
    expect(
      format(
        ny,
        localOffset: east,
        locale: const Locale('zh', 'TW'),
        capturedUtcOffsetMinutes: -300,
      ),
      '當地 21:15 · 本機 次日 10:15',
    );
    final midnight = shot('2024.02.01', '00:00', DateTime.utc(2024, 1, 31, 16));
    expect(format(midnight, localOffset: west), '当地 00:00 · 本机 前日 11:00');
    expect(format(midnight, localOffset: east), '00:00');
  });
  test('DST transition uses the offset at each instant', () {
    final before = shot(
      '2024.03.10',
      '06:59',
      DateTime.utc(2024, 3, 10, 6, 59),
    );
    final after = shot('2024.03.10', '07:00', DateTime.utc(2024, 3, 10, 7));
    expect(format(before, localOffset: west), '当地 06:59 · 本机 01:59');
    expect(
      format(after, localOffset: const Duration(hours: -4)),
      '当地 07:00 · 本机 03:00',
    );
  });
  test('same zone, missing evidence and contradictory labels stay single', () {
    expect(format(ny, localOffset: west), ny.timeLabel);
    for (final photo in [
      shot('2024.01.31', '21:15', null),
      ny.copyWith(takenAtMs: 0),
      ny.copyWith(dateLabel: '2024.02.31'),
      ny.copyWith(dateLabel: ''),
      ny.copyWith(timeLabel: '24:00'),
      ny.copyWith(timeLabel: '21:14'),
      ny.copyWith(dateLabel: '2023.01.31'),
      ny.copyWith(timeLabel: ''),
      shot(
        '2024.01.31',
        '21:15',
        null,
      ).copyWith(capturedAtEpochMs: ny.takenAtMs),
    ]) {
      expect(format(photo, localOffset: east), photo.timeLabel);
    }
    expect(
      format(ny, localOffset: east, capturedUtcOffsetMinutes: 900),
      ny.timeLabel,
    );
    expect(
      format(ny, localOffset: east, capturedUtcOffsetMinutes: 0),
      ny.timeLabel,
    );
    expect(
      format(
        shot('2024.01.31', '21:15', null),
        localOffset: east,
        capturedUtcOffsetMinutes: -300,
      ),
      ny.timeLabel,
    );
  });
  test('cache reuses generated text and refreshes after edit and restore', () {
    final first = format(ny, localOffset: east);
    expect(identical(first, format(ny, localOffset: east)), isTrue);
    final state = PhotoMetadataOverride.fromPhoto(ny);
    final moved = PhotoMetadataOverrideHelper.apply([
      state,
    ], PhotoDateCityEdit(day: DateTime(2024, 7, 1)));
    PhotoItem project(CaptureDate d) => ny.copyWith(
      takenAtMs: d.takenAtMs,
      dateLabel: d.dateLabel,
      timeLabel: d.timeLabel,
    );
    expect(
      format(project(moved.single.date), localOffset: const Duration(hours: 9)),
      '当地 21:15 · 本机 次日 11:15',
    );
    expect(
      format(
        ny.copyWith(takenAtMs: ny.takenAtMs! + 3600000),
        localOffset: east,
      ),
      '当地 21:15 · 本机 次日 11:15',
    );
    final restored = PhotoMetadataOverrideHelper.apply(
      moved,
      const PhotoDateCityEdit.restore(),
    );
    expect(format(project(restored.single.date), localOffset: east), first);
  });
  test('last valid December day is the only New Year eve', () {
    for (final (year, last) in [(2024, 29), (2023, 30)]) {
      for (var day = 28; day <= 30; day++) {
        expect(
          LunarCalendar.resolveTraditionalFestival(
            LunarDate(year: year, month: 12, day: day),
            year,
          ),
          day == last ? '除夕' : null,
        );
      }
    }
  });
  test('regular and leap month festivals match JVM examples', () {
    for (final (m, d, s, t) in [
      (1, 1, '春节', '春節'),
      (1, 15, '元宵', '元宵'),
      (5, 5, '端午', '端午'),
      (7, 7, '七夕', '七夕'),
      (8, 15, '中秋', '中秋'),
      (9, 9, '重阳', '重陽'),
      (12, 8, '腊八', '臘八'),
    ]) {
      final date = LunarDate(year: 2024, month: m, day: d);
      expect(LunarCalendar.resolveTraditionalFestival(date, 2024), s);
      expect(
        LunarCalendar.resolveTraditionalFestival(date, 2024, traditional: true),
        t,
      );
    }
    expect(
      LunarCalendar.resolveTraditionalFestival(
        const LunarDate(year: 2009, month: 5, day: 5, isLeapMonth: true),
        2009,
      ),
      isNull,
    );
    expect(
      LunarCalendar.resolveTraditionalFestival(
        const LunarDate(year: 2023, month: 1, day: 1),
        2024,
      ),
      isNull,
    );
  });
  test('all valid lunar dates have the same UTF-8 digest as Kotlin', () {
    final buffer = StringBuffer();
    for (var year = 1900; year <= 2100; year++) {
      for (var month = 1; month <= 12; month++) {
        for (final leap in [false, true]) {
          for (var day = 1; day <= 30; day++) {
            if (!LunarCalendar.isValidLunarDate(
              year,
              month,
              day,
              isLeapMonth: leap,
            )) {
              continue;
            }
            final date = LunarDate(
              year: year,
              month: month,
              day: day,
              isLeapMonth: leap,
            );
            for (final traditional in [false, true]) {
              final label = date.formatChinese(
                includeYear: true,
                traditional: traditional,
              );
              final festival =
                  LunarCalendar.resolveTraditionalFestival(
                    date,
                    year,
                    traditional: traditional,
                  ) ??
                  '';
              buffer.writeln('$label|$festival');
            }
          }
        }
      }
    }
    expect(
      SyncCryptoHelper.sha256Hex(buffer.toString()),
      'b885de747c1f9a827fb145ea73c999df53b3dde8287553cf78da4bf76b7542f8',
    );
  });

  test('traditional formatting keeps legacy prefix rules', () {
    expect(
      const LunarDate(
        year: 2024,
        month: 12,
        day: 29,
      ).formatChinese(includeYear: true, traditional: true),
      '農曆2024年臘月廿九',
    );
    expect(
      LunarCalendar.formatMonthDay(5, 5, isLeapMonth: true, traditional: true),
      '閏五月初五',
    );
    expect(LunarCalendar.formatMonthDay(12, 29), '农历腊月廿九');
  });
}
