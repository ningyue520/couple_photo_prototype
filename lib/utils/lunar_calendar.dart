import 'package:flutter/foundation.dart';

/// 农历日期值对象（支持 1900–2100 年及闰月表示）。
@immutable
class LunarDate {
  const LunarDate({
    required this.year,
    required this.month,
    required this.day,
    this.isLeapMonth = false,
  });

  final int year;
  final int month;
  final int day;
  final bool isLeapMonth;

  /// 标准存储日期串 `YYYY.MM.DD`（与 `AnniversaryItem.date` 格式一致）。
  String toStorageDate() {
    final y = year.toString().padLeft(4, '0');
    final m = month.toString().padLeft(2, '0');
    final d = day.toString().padLeft(2, '0');
    return '$y.$m.$d';
  }

  /// 中文月日展示文案，例如「农历八月十五」「闰六月初十」。
  String formatChinese({
    bool traditional = false,
    bool includeYear = false,
    bool withPrefix = true,
  }) {
    return LunarCalendar.formatLunarDate(
      this,
      includeYear: includeYear,
      withPrefix: withPrefix,
      traditional: traditional,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is LunarDate &&
            other.year == year &&
            other.month == month &&
            other.day == day &&
            other.isLeapMonth == isLeapMonth;
  }

  @override
  int get hashCode => Object.hash(year, month, day, isLeapMonth);

  @override
  String toString() =>
      'LunarDate(year: $year, month: $month, day: $day, isLeapMonth: $isLeapMonth)';
}

/// 某农历年份下解析出的公历发生日及回落标记。
@immutable
class ResolvedLunarOccurrence {
  const ResolvedLunarOccurrence({
    required this.solarDate,
    required this.actualLunarDate,
    this.isLeapMonthFallback = false,
    this.isDayClamped = false,
  });

  /// 对应的公历本地日期（年月日，时分秒为 0）。
  final DateTime solarDate;

  /// 该年实际生效的农历日期（平年无闰月时回落为正同月；小月无三十时回落为廿九）。
  final LunarDate actualLunarDate;

  /// 是否触发了「平年无此闰月 → 回落正同月」规则。
  final bool isLeapMonthFallback;

  /// 是否触发了「该月为小月无三十 → 回落廿九」规则。
  final bool isDayClamped;
}

/// 1900–2100 年离线纯 Dart 公农历互转与闰月算法引擎。
///
/// 采用经典 201 项 20-bit 压缩整型位图（零外部依赖，与 Android `LunarCalendarEngine.kt` 100% 一致）：
/// - 低 4 位 (`info & 0x0000F`)：当年闰几月（0 表示无闰月，1–12 表示闰该月）；
/// - 中 12 位 (`0x08000 >> (month - 1)`)：1–12 月大小月标记（1 = 30 天，0 = 29 天）；
/// - 第 17 位 (`info & 0x10000`)：当年闰月大小月标记（1 = 30 天，0 = 29 天）；
/// - 公历 1900-01-31 为基准日，对应农历 1900 年正月初一。
class LunarCalendar {
  const LunarCalendar._();

  static const int minYear = 1900;
  static const int maxYear = 2100;

  static final DateTime _baseSolarUtc = DateTime.utc(1900, 1, 31);

  /// 1900–2100 年共 201 年标准农历位图数据。
  static const List<int> lunarInfo = <int>[
    0x04bd8, 0x04ae0, 0x0a570, 0x054d5, 0x0d260, 0x0d950, 0x16554, 0x056a0, 0x09ad0, 0x055d2, // 1900-1909
    0x04ae0, 0x0a5b6, 0x0a4d0, 0x0d250, 0x1d255, 0x0b540, 0x0d6a0, 0x0ada2, 0x095b0, 0x14977, // 1910-1919
    0x04970, 0x0a4b0, 0x0b4b5, 0x06a50, 0x06d40, 0x1ab54, 0x02b60, 0x09570, 0x052f2, 0x04970, // 1920-1929
    0x06566, 0x0d4a0, 0x0ea50, 0x06e95, 0x05ad0, 0x02b60, 0x186e3, 0x092e0, 0x1c8d7, 0x0c950, // 1930-1939
    0x0d4a0, 0x1d8a6, 0x0b550, 0x056a0, 0x1a5b4, 0x025d0, 0x092d0, 0x0d2b2, 0x0a950, 0x0b557, // 1940-1949
    0x06ca0, 0x0b550, 0x15355, 0x04da0, 0x0a5b0, 0x14573, 0x052b0, 0x0a9a8, 0x0e950, 0x06aa0, // 1950-1959
    0x0aea6, 0x0ab50, 0x04b60, 0x0aae4, 0x0a570, 0x05260, 0x0f263, 0x0d950, 0x05b57, 0x056a0, // 1960-1969
    0x096d0, 0x04dd5, 0x04ad0, 0x0a4d0, 0x0d4d4, 0x0d250, 0x0d558, 0x0b540, 0x0b6a0, 0x195a6, // 1970-1979
    0x095b0, 0x049b0, 0x0a974, 0x0a4b0, 0x0b27a, 0x06a50, 0x06d40, 0x0af46, 0x0ab60, 0x09570, // 1980-1989
    0x04af5, 0x04970, 0x064b0, 0x074a3, 0x0ea50, 0x06b58, 0x055c0, 0x0ab60, 0x096d5, 0x092e0, // 1990-1999
    0x0c960, 0x0d954, 0x0d4a0, 0x0da50, 0x07552, 0x056a0, 0x0abb7, 0x025d0, 0x092d0, 0x0cab5, // 2000-2009
    0x0a950, 0x0b4a0, 0x0baa4, 0x0ad50, 0x055d9, 0x04ba0, 0x0a5b0, 0x15176, 0x052b0, 0x0a930, // 2010-2019
    0x07954, 0x06aa0, 0x0ad50, 0x05b52, 0x04b60, 0x0a6e6, 0x0a4e0, 0x0d260, 0x0ea65, 0x0d530, // 2020-2029
    0x05aa0, 0x076a3, 0x096d0, 0x04afb, 0x04ad0, 0x0a4d0, 0x1d0b6, 0x0d250, 0x0d520, 0x0dd45, // 2030-2039
    0x0b5a0, 0x056d0, 0x055b2, 0x049b0, 0x0a577, 0x0a4b0, 0x0aa50, 0x1b255, 0x06d20, 0x0ada0, // 2040-2049
    0x14b63, 0x09370, 0x049f8, 0x04970, 0x064b0, 0x168a6, 0x0ea50, 0x06b20, 0x1a6c4, 0x0aae0, // 2050-2059
    0x0a2e0, 0x0d2e3, 0x0c960, 0x0d557, 0x0d4a0, 0x0da50, 0x05d55, 0x056a0, 0x0a6d0, 0x055d4, // 2060-2069
    0x052d0, 0x0a9b8, 0x0a950, 0x0b4a0, 0x0b6a6, 0x0ad50, 0x055a0, 0x0aba4, 0x0a5b0, 0x052b0, // 2070-2079
    0x0b273, 0x06930, 0x07337, 0x06aa0, 0x0ad50, 0x14b55, 0x04b60, 0x0a570, 0x054e4, 0x0d160, // 2080-2089
    0x0e968, 0x0d520, 0x0daa0, 0x16aa6, 0x056d0, 0x04ae0, 0x0a9d4, 0x0a2d0, 0x0d150, 0x0f252, // 2090-2099
    0x0d520, // 2100
  ];

  static const List<String> _monthNames = <String>[
    '',
    '正月',
    '二月',
    '三月',
    '四月',
    '五月',
    '六月',
    '七月',
    '八月',
    '九月',
    '十月',
    '冬月',
    '腊月',
  ];

  static const List<String> _dayPrefixes = <String>['初', '十', '廿', '三'];

  static const List<String> _dayDigits = <String>[
    '十',
    '一',
    '二',
    '三',
    '四',
    '五',
    '六',
    '七',
    '八',
    '九',
  ];

  /// 返回指定农历年的闰月月份（1–12），无闰月返回 0。
  static int leapMonthOfYear(int lunarYear) {
    if (lunarYear < minYear || lunarYear > maxYear) return 0;
    return lunarInfo[lunarYear - minYear] & 0xF;
  }

  /// 返回指定农历年闰月天数（无闰月返回 0，大月 30，小月 29）。
  static int leapMonthDays(int lunarYear) {
    if (leapMonthOfYear(lunarYear) == 0) return 0;
    return (lunarInfo[lunarYear - minYear] & 0x10000) != 0 ? 30 : 29;
  }

  /// 返回指定农历年正常第 [lunarMonth] 月（1–12）的天数（29 或 30）。
  static int monthDays(int lunarYear, int lunarMonth) {
    if (lunarYear < minYear ||
        lunarYear > maxYear ||
        lunarMonth < 1 ||
        lunarMonth > 12) {
      return 0;
    }
    return (lunarInfo[lunarYear - minYear] & (0x10000 >> lunarMonth)) != 0
        ? 30
        : 29;
  }

  /// 返回指定农历年总天数。
  static int yearDays(int lunarYear) {
    if (lunarYear < minYear || lunarYear > maxYear) return 0;
    final info = lunarInfo[lunarYear - minYear];
    var sum = 348; // 12 * 29
    for (var mask = 0x8000; mask > 0x8; mask >>= 1) {
      if ((info & mask) != 0) sum += 1;
    }
    return sum + leapMonthDays(lunarYear);
  }

  /// 校验给定农历年月日与闰月标记是否有效。
  static bool isValidLunarDate(
    int year,
    int month,
    int day, {
    bool isLeapMonth = false,
  }) {
    if (year < minYear || year > maxYear) return false;
    if (month < 1 || month > 12 || day < 1) return false;
    if (isLeapMonth) {
      if (leapMonthOfYear(year) != month) return false;
      return day <= leapMonthDays(year);
    }
    return day <= monthDays(year, month);
  }

  /// 公历日期转农历日期；超出 1900-01-31 至 2101-01-28 支持范围返回 `null`。
  static LunarDate? solarToLunar(DateTime solarDate) {
    final targetUtc = DateTime.utc(
      solarDate.year,
      solarDate.month,
      solarDate.day,
    );
    var offset = targetUtc.difference(_baseSolarUtc).inDays;
    if (offset < 0) return null;

    var year = minYear;
    while (year <= maxYear) {
      final daysInYear = yearDays(year);
      if (offset < daysInYear) break;
      offset -= daysInYear;
      year++;
    }
    if (year > maxYear) return null;

    final leap = leapMonthOfYear(year);
    for (var month = 1; month <= 12; month++) {
      final normalDays = monthDays(year, month);
      if (offset < normalDays) {
        return LunarDate(
          year: year,
          month: month,
          day: offset + 1,
          isLeapMonth: false,
        );
      }
      offset -= normalDays;

      if (leap == month) {
        final leapDays = leapMonthDays(year);
        if (offset < leapDays) {
          return LunarDate(
            year: year,
            month: month,
            day: offset + 1,
            isLeapMonth: true,
          );
        }
        offset -= leapDays;
      }
    }

    return null;
  }

  /// 农历日期转公历本地日期；若农历日期无效（如非闰月年传 `isLeapMonth: true`）返回 `null`。
  static DateTime? lunarToSolar(
    int lunarYear,
    int lunarMonth,
    int lunarDay, {
    bool isLeapMonth = false,
  }) {
    if (!isValidLunarDate(
      lunarYear,
      lunarMonth,
      lunarDay,
      isLeapMonth: isLeapMonth,
    )) {
      return null;
    }

    var offset = 0;
    for (var y = minYear; y < lunarYear; y++) {
      offset += yearDays(y);
    }

    final leap = leapMonthOfYear(lunarYear);
    for (var m = 1; m < lunarMonth; m++) {
      offset += monthDays(lunarYear, m);
      if (leap == m) {
        offset += leapMonthDays(lunarYear);
      }
    }
    if (isLeapMonth && leap == lunarMonth) {
      offset += monthDays(lunarYear, lunarMonth);
    }
    offset += lunarDay - 1;

    final utc = _baseSolarUtc.add(Duration(days: offset));
    return DateTime(utc.year, utc.month, utc.day);
  }

  /// 在指定农历年份 [lunarYear] 解析目标农历月日的公历发生日：
  /// - 若目标为闰月但当年无此闰月，自动回落至当年正同月，并标记 `isLeapMonthFallback = true`；
  /// - 若目标日超出当年该月实际天数（例如三十落入 29 天小月），自动钳制为该月最后一天并标记 `isDayClamped = true`。
  static ResolvedLunarOccurrence? resolveOccurrenceInLunarYear({
    required int lunarYear,
    required int targetMonth,
    required int targetDay,
    bool targetIsLeapMonth = false,
  }) {
    if (lunarYear < minYear ||
        lunarYear > maxYear ||
        targetMonth < 1 ||
        targetMonth > 12 ||
        targetDay < 1 ||
        targetDay > 30) {
      return null;
    }

    final leap = leapMonthOfYear(lunarYear);
    final actualIsLeap = targetIsLeapMonth && leap == targetMonth;
    final isLeapFallback = targetIsLeapMonth && !actualIsLeap;

    final maxDays = actualIsLeap
        ? leapMonthDays(lunarYear)
        : monthDays(lunarYear, targetMonth);
    if (maxDays <= 0) return null;

    final clampedDay = targetDay.clamp(1, maxDays);
    final isDayClamped = clampedDay != targetDay;

    final solar = lunarToSolar(
      lunarYear,
      targetMonth,
      clampedDay,
      isLeapMonth: actualIsLeap,
    );
    if (solar == null) return null;

    return ResolvedLunarOccurrence(
      solarDate: solar,
      actualLunarDate: LunarDate(
        year: lunarYear,
        month: targetMonth,
        day: clampedDay,
        isLeapMonth: actualIsLeap,
      ),
      isLeapMonthFallback: isLeapFallback,
      isDayClamped: isDayClamped,
    );
  }

  /// Leap months do not repeat festivals of the regular month.
  static String? resolveTraditionalFestival(
    LunarDate date,
    int lunarYear, {
    bool traditional = false,
  }) {
    if (date.isLeapMonth ||
        date.year != lunarYear ||
        !isValidLunarDate(lunarYear, date.month, date.day)) {
      return null;
    }
    if (date.month == 12 && date.day == monthDays(lunarYear, 12)) return '除夕';
    return switch ((date.month, date.day)) {
      (1, 1) => traditional ? '春節' : '春节',
      (1, 15) => '元宵',
      (5, 5) => '端午',
      (7, 7) => '七夕',
      (8, 15) => '中秋',
      (9, 9) => traditional ? '重陽' : '重阳',
      (12, 8) => traditional ? '臘八' : '腊八',
      _ => null,
    };
  }

  static String formatMonthOnly(
    int month, {
    bool traditional = false,
    bool isLeapMonth = false,
  }) {
    if (month < 1 || month > 12) return '';
    final name = traditional && month == 12 ? '臘月' : _monthNames[month];
    if (traditional && isLeapMonth) return '閏$name';
    return isLeapMonth ? '闰$name' : name;
  }

  /// 格式化农历日，例如「初一」「初十」「十五」「二十」「廿九」「三十」。
  static String formatDayOnly(int day) {
    if (day < 1 || day > 30) return '';
    if (day == 10) return '初十';
    if (day == 20) return '二十';
    if (day == 30) return '三十';
    return '${_dayPrefixes[day ~/ 10]}${_dayDigits[day % 10]}';
  }

  /// 格式化中文农历月日，例如「农历八月十五」「闰六月初十」。
  static String formatMonthDay(
    int month,
    int day, {
    bool isLeapMonth = false,
    bool withPrefix = true,
    bool traditional = false,
  }) {
    final m = formatMonthOnly(
      month,
      traditional: traditional,
      isLeapMonth: isLeapMonth,
    );
    final d = formatDayOnly(day);
    if (m.isEmpty || d.isEmpty) return '';
    if (isLeapMonth) {
      return '$m$d';
    }
    final prefix = traditional ? '農曆' : '农历';
    return withPrefix ? '$prefix$m$d' : '$m$d';
  }

  /// 格式化完整 [LunarDate]。
  static String formatLunarDate(
    LunarDate date, {
    bool includeYear = false,
    bool withPrefix = true,
    bool traditional = false,
  }) {
    final m = formatMonthOnly(
      date.month,
      traditional: traditional,
      isLeapMonth: date.isLeapMonth,
    );
    final d = formatDayOnly(date.day);
    if (m.isEmpty || d.isEmpty) return '';
    if (includeYear) {
      final prefix = traditional ? '農曆' : '农历';
      return withPrefix ? '$prefix${date.year}年$m$d' : '${date.year}年$m$d';
    }
    return formatMonthDay(
      date.month,
      date.day,
      isLeapMonth: date.isLeapMonth,
      withPrefix: withPrefix,
      traditional: traditional,
    );
  }
}
