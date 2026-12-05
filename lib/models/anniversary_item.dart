import 'package:flutter/foundation.dart';

import '../utils/lunar_calendar.dart';

/// 单条情侣纪念日记录（V8.0 原地兼容扩展：支持公/农历、闰月、提前提醒天数与开关）。
@immutable
class AnniversaryItem {
  const AnniversaryItem({
    required this.id,
    required this.title,
    required this.date,
    this.repeatYearly = true,
    this.isPrimary = false,
    this.calendarType = calendarTypeSolar,
    this.isLeapMonth = false,
    this.leadDays = defaultLeadDays,
    this.reminderEnabled = false,
  });

  static const String calendarTypeSolar = 'solar';
  static const String calendarTypeLunar = 'lunar';
  static const List<int> defaultLeadDays = <int>[7, 1, 0];

  /// 唯一标识符。
  final String id;

  /// 纪念日名称，如「在一起」「TA 的生日」「第一次看海」。
  final String title;

  /// 标准日期字符串 `YYYY.MM.DD`。
  /// - 当 [calendarType] 为 `'solar'` 时表示公历年月日；
  /// - 当 [calendarType] 为 `'lunar'` 时表示农历年月日（如 `2025.06.10` 配 `isLeapMonth: true` 表示农历 2025 年闰六月初十）。
  final String date;

  /// `true` 表示每年循环纪念，`false` 表示单次倒数目标日。
  final bool repeatYearly;

  /// 是否为主纪念日（驱动顶栏相伴天数、往年今日里程碑与明信片相伴天数）。
  final bool isPrimary;

  /// 历法类型：`'solar'`（公历，默认）或 `'lunar'`（农历）。
  final String calendarType;

  /// 当 [calendarType] 为 `'lunar'` 时，是否指明为闰月（默认 `false`）。
  final bool isLeapMonth;

  /// 离线提醒提前天数列表（例如 `[7, 1, 0]` 表示提前 7 天、提前 1 天、当天）。
  final List<int> leadDays;

  /// 是否开启本地离线提醒（默认 `false`）。
  final bool reminderEnabled;

  bool get isLunar => calendarType == calendarTypeLunar;
  bool get isSolar => !isLunar;

  /// 规范化历法类型字符串，未知值安全回落为 `'solar'`。
  static String normalizeCalendarType(String? raw) {
    return raw?.trim().toLowerCase() == calendarTypeLunar
        ? calendarTypeLunar
        : calendarTypeSolar;
  }

  /// 规范化提前提醒天数（去重、限制在 `0..30` 天、按降序稳定排列）。
  static List<int> normalizeLeadDays(Iterable<int>? raw) {
    if (raw == null) return defaultLeadDays;
    final unique = <int>{};
    for (final value in raw) {
      if (value >= 0 && value <= 30) {
        unique.add(value);
      }
    }
    final sorted = unique.toList()..sort((a, b) => b.compareTo(a));
    return List<int>.unmodifiable(sorted);
  }

  /// 校验并格式化农历存储日期 `YYYY.MM.DD`（支持 1900–2100 农历二月三十、闰月等合法农历日期）。
  static String? normalizeLunarDate(String raw, {bool isLeapMonth = false}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final parts = trimmed.split(RegExp(r'[./-]'));
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    if (!LunarCalendar.isValidLunarDate(y, m, d, isLeapMonth: isLeapMonth)) {
      return null;
    }
    return '${y.toString().padLeft(4, '0')}.'
        '${m.toString().padLeft(2, '0')}.'
        '${d.toString().padLeft(2, '0')}';
  }

  /// 解析农历年月日组件（仅在 [isLunar] 为 `true` 时有意义）。
  LunarDate? get parsedLunarDate {
    if (!isLunar) return null;
    final parts = date.trim().split(RegExp(r'[./-]'));
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    if (!LunarCalendar.isValidLunarDate(y, m, d, isLeapMonth: isLeapMonth)) {
      return null;
    }
    return LunarDate(year: y, month: m, day: d, isLeapMonth: isLeapMonth);
  }

  /// 返回适合展示的日期文案：公历为 `YYYY.MM.DD`，农历为「农历八月十五」/「闰六月初十」。
  String get displayDateLabel {
    if (isLunar) {
      final lunar = parsedLunarDate;
      if (lunar != null) {
        return LunarCalendar.formatMonthDay(
          lunar.month,
          lunar.day,
          isLeapMonth: lunar.isLeapMonth,
        );
      }
    }
    return date;
  }

  AnniversaryItem copyWith({
    String? id,
    String? title,
    String? date,
    bool? repeatYearly,
    bool? isPrimary,
    String? calendarType,
    bool? isLeapMonth,
    List<int>? leadDays,
    bool? reminderEnabled,
  }) {
    final nextCalendarType = calendarType == null
        ? this.calendarType
        : normalizeCalendarType(calendarType);
    final nextIsLeap = nextCalendarType == calendarTypeLunar
        ? (isLeapMonth ?? this.isLeapMonth)
        : false;
    return AnniversaryItem(
      id: id ?? this.id,
      title: title ?? this.title,
      date: date ?? this.date,
      repeatYearly: repeatYearly ?? this.repeatYearly,
      isPrimary: isPrimary ?? this.isPrimary,
      calendarType: nextCalendarType,
      isLeapMonth: nextIsLeap,
      leadDays: leadDays == null ? this.leadDays : normalizeLeadDays(leadDays),
      reminderEnabled: reminderEnabled ?? this.reminderEnabled,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'title': title,
    'date': date,
    'repeatYearly': repeatYearly,
    'isPrimary': isPrimary,
    'calendarType': calendarType,
    'isLeapMonth': isLunar && isLeapMonth,
    'leadDays': List<int>.from(leadDays),
    'reminderEnabled': reminderEnabled,
  };

  /// 解析 JSON 对象；字段缺失或日期格式非法时返回 `null`。
  /// 100% 向后兼容 V7.x 无 `calendarType`/`isLeapMonth`/`leadDays`/`reminderEnabled` 的旧记录。
  static AnniversaryItem? tryFromJson(
    Object? raw, {
    required String? Function(String date) normalizeDate,
  }) {
    if (raw is! Map) return null;
    final rawId = raw['id'];
    final rawTitle = raw['title'];
    final rawDate = raw['date'];
    if (rawId is! String || rawTitle is! String || rawDate is! String) {
      return null;
    }
    final cleanId = rawId.trim();
    final cleanTitle = rawTitle.trim();
    final calendarType = normalizeCalendarType(
      raw['calendarType'] is String ? raw['calendarType'] as String : null,
    );
    final isLeapMonth =
        calendarType == calendarTypeLunar && raw['isLeapMonth'] == true;
    final normalizedDate = calendarType == calendarTypeLunar
        ? normalizeLunarDate(rawDate, isLeapMonth: isLeapMonth)
        : normalizeDate(rawDate);
    if (cleanId.isEmpty || cleanTitle.isEmpty || normalizedDate == null) {
      return null;
    }
    final repeatYearly = raw['repeatYearly'] is bool
        ? raw['repeatYearly'] as bool
        : true;
    final isPrimary = raw['isPrimary'] is bool
        ? raw['isPrimary'] as bool
        : false;
    final rawLeadDays = raw['leadDays'];
    final List<int> parsedLeadDays;
    if (rawLeadDays is List) {
      parsedLeadDays = normalizeLeadDays(
        rawLeadDays
            .whereType<num>()
            .where((n) => n.isFinite)
            .map((n) => n.toInt()),
      );
    } else {
      parsedLeadDays = defaultLeadDays;
    }
    final reminderEnabled = raw['reminderEnabled'] is bool
        ? raw['reminderEnabled'] as bool
        : false;

    return AnniversaryItem(
      id: cleanId,
      title: cleanTitle,
      date: normalizedDate,
      repeatYearly: repeatYearly,
      isPrimary: isPrimary,
      calendarType: calendarType,
      isLeapMonth: isLeapMonth,
      leadDays: parsedLeadDays,
      reminderEnabled: reminderEnabled,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is AnniversaryItem &&
            other.id == id &&
            other.title == title &&
            other.date == date &&
            other.repeatYearly == repeatYearly &&
            other.isPrimary == isPrimary &&
            other.calendarType == calendarType &&
            other.isLeapMonth == isLeapMonth &&
            listEquals(other.leadDays, leadDays) &&
            other.reminderEnabled == reminderEnabled;
  }

  @override
  int get hashCode => Object.hash(
    id,
    title,
    date,
    repeatYearly,
    isPrimary,
    calendarType,
    isLeapMonth,
    Object.hashAll(leadDays),
    reminderEnabled,
  );

  @override
  String toString() =>
      'AnniversaryItem(id: $id, title: $title, date: $date, '
      'repeatYearly: $repeatYearly, isPrimary: $isPrimary, '
      'calendarType: $calendarType, isLeapMonth: $isLeapMonth, '
      'leadDays: $leadDays, reminderEnabled: $reminderEnabled)';
}

/// 相对于特定日期计算出的纪念日只读视图模型（统一支持公历与农历）。
@immutable
class ResolvedAnniversary {
  const ResolvedAnniversary({
    required this.item,
    required this.nextOccurrence,
    required this.daysUntil,
    required this.anniversaryNumber,
    required this.elapsedDays,
    this.isLeapMonthFallback = false,
    this.isLunarDayClamped = false,
    this.effectiveLunarDate,
  });

  final AnniversaryItem item;

  /// 本次或下一次到来的本地公历日期（用于日历徽章显示月与日及月历高亮）。
  final DateTime nextOccurrence;

  /// 距今剩余天数：`0` = 就是今天，`> 0` = 还有 N 天，单次已过期为负数 `< 0`。
  final int daysUntil;

  /// 每年循环且原始年份早于本次发生年份时的周年数；否则为 `null`。
  final int? anniversaryNumber;

  /// 从原始日期起至今已相伴 / 已过去的天数（含当天）；未来日期为 `null`。
  final int? elapsedDays;

  /// 农历闰月纪念日在平年无对应闰月时，是否回落至正同月计算。
  final bool isLeapMonthFallback;

  /// 农历三十在小月（29 天）年份是否钳制为廿九。
  final bool isLunarDayClamped;

  /// 若为农历纪念日，记录本次发生日对应的实际农历日期。
  final LunarDate? effectiveLunarDate;

  bool get isToday => daysUntil == 0;
  bool get isExpired => daysUntil < 0;

  /// 闰月平年回落或大小月顺延时的友好提示文案；无回落时返回 `null`。
  String? get fallbackNote {
    if (isLeapMonthFallback) {
      final actual = effectiveLunarDate;
      if (actual != null) {
        final actualLabel = LunarCalendar.formatMonthDay(
          actual.month,
          actual.day,
          isLeapMonth: false,
          withPrefix: false,
        );
        return '今年无闰月，按$actualLabel计算';
      }
      return '今年无闰月，按正同月计算';
    }
    if (isLunarDayClamped) {
      return '今年该月为小月，按廿九计算';
    }
    return null;
  }

  /// 首页方案 2 卡片展示名称：主「在一起」满周年时优雅拼装「在一起 N 周年」。
  String get cardTitle {
    final n = anniversaryNumber;
    if (n != null && n > 0 && item.title == '在一起') {
      return '在一起 $n 周年';
    }
    return item.title;
  }

  /// 首页方案 2 卡片倒计时文案：`就是今天` / `还有 N 天` / `已过 N 天`。
  String get cardCountdownLabel {
    if (daysUntil == 0) return '就是今天';
    if (daysUntil > 0) return '还有 $daysUntil 天';
    return '已过 ${-daysUntil} 天';
  }

  /// 瘦身版 B 面板右侧倒计时文案：`就是今天` / `N 天后` / `已过 N 天`。
  String get panelCountdownLabel {
    if (daysUntil == 0) return '就是今天';
    if (daysUntil > 0) return '$daysUntil 天后';
    return '已过 ${-daysUntil} 天';
  }

  /// 瘦身版 B 面板条目副标题（公历 100% 保持原格式，农历清晰标注历法与平年闰月回落）。
  String get panelSubtitle {
    if (item.isLunar) {
      final base = item.displayDateLabel;
      final note = fallbackNote;
      if (item.isPrimary && elapsedDays != null) {
        return note == null
            ? '$base · 已 $elapsedDays 天'
            : '$base · 已 $elapsedDays 天（$note）';
      }
      final mode = item.repeatYearly ? '每年' : '单次';
      return note == null ? '$base · $mode' : '$base · $mode（$note）';
    }
    if (item.isPrimary && elapsedDays != null) {
      return '${item.date} · 已 $elapsedDays 天';
    }
    if (item.repeatYearly) {
      return '${item.date} · 每年';
    }
    return '${item.date} · 单次';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ResolvedAnniversary &&
            other.item == item &&
            other.nextOccurrence == nextOccurrence &&
            other.daysUntil == daysUntil &&
            other.anniversaryNumber == anniversaryNumber &&
            other.elapsedDays == elapsedDays &&
            other.isLeapMonthFallback == isLeapMonthFallback &&
            other.isLunarDayClamped == isLunarDayClamped &&
            other.effectiveLunarDate == effectiveLunarDate;
  }

  @override
  int get hashCode => Object.hash(
    item,
    nextOccurrence,
    daysUntil,
    anniversaryNumber,
    elapsedDays,
    isLeapMonthFallback,
    isLunarDayClamped,
    effectiveLunarDate,
  );
}
