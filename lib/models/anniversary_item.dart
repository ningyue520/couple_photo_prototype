import 'package:flutter/foundation.dart';

/// 单条情侣纪念日记录。
@immutable
class AnniversaryItem {
  const AnniversaryItem({
    required this.id,
    required this.title,
    required this.date,
    this.repeatYearly = true,
    this.isPrimary = false,
  });

  /// 唯一标识符。
  final String id;

  /// 纪念日名称，如「在一起」「TA 的生日」「第一次看海」。
  final String title;

  /// 标准日期字符串 `YYYY.MM.DD`。
  final String date;

  /// `true` 表示每年循环纪念，`false` 表示单次倒数目标日。
  final bool repeatYearly;

  /// 是否为主纪念日（驱动顶栏相伴天数、往年今日里程碑与明信片相伴天数）。
  final bool isPrimary;

  AnniversaryItem copyWith({
    String? id,
    String? title,
    String? date,
    bool? repeatYearly,
    bool? isPrimary,
  }) {
    return AnniversaryItem(
      id: id ?? this.id,
      title: title ?? this.title,
      date: date ?? this.date,
      repeatYearly: repeatYearly ?? this.repeatYearly,
      isPrimary: isPrimary ?? this.isPrimary,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'title': title,
    'date': date,
    'repeatYearly': repeatYearly,
    'isPrimary': isPrimary,
  };

  /// 解析 JSON 对象；字段缺失或日期格式非法时返回 `null`。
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
    final normalizedDate = normalizeDate(rawDate);
    if (cleanId.isEmpty || cleanTitle.isEmpty || normalizedDate == null) {
      return null;
    }
    final repeatYearly = raw['repeatYearly'] is bool
        ? raw['repeatYearly'] as bool
        : true;
    final isPrimary = raw['isPrimary'] is bool
        ? raw['isPrimary'] as bool
        : false;
    return AnniversaryItem(
      id: cleanId,
      title: cleanTitle,
      date: normalizedDate,
      repeatYearly: repeatYearly,
      isPrimary: isPrimary,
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
            other.isPrimary == isPrimary;
  }

  @override
  int get hashCode => Object.hash(id, title, date, repeatYearly, isPrimary);

  @override
  String toString() =>
      'AnniversaryItem(id: $id, title: $title, date: $date, '
      'repeatYearly: $repeatYearly, isPrimary: $isPrimary)';
}

/// 相对于特定日期计算出的纪念日只读视图模型。
@immutable
class ResolvedAnniversary {
  const ResolvedAnniversary({
    required this.item,
    required this.nextOccurrence,
    required this.daysUntil,
    required this.anniversaryNumber,
    required this.elapsedDays,
  });

  final AnniversaryItem item;

  /// 本次或下一次到来的本地日期（用于日历徽章显示月与日）。
  final DateTime nextOccurrence;

  /// 距今剩余天数：`0` = 就是今天，`> 0` = 还有 N 天，单次已过期为负数 `< 0`。
  final int daysUntil;

  /// 每年循环且原始年份早于 `nextOccurrence.year` 时的周年数；否则为 `null`。
  final int? anniversaryNumber;

  /// 从原始日期起至今已相伴 / 已过去的天数（含当天）；未来日期为 `null`。
  final int? elapsedDays;

  bool get isToday => daysUntil == 0;
  bool get isExpired => daysUntil < 0;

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

  /// 瘦身版 B 面板条目副标题。
  String get panelSubtitle {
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
            other.elapsedDays == elapsedDays;
  }

  @override
  int get hashCode => Object.hash(
    item,
    nextOccurrence,
    daysUntil,
    anniversaryNumber,
    elapsedDays,
  );
}
