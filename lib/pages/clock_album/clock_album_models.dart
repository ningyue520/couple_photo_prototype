import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../models/anniversary_item.dart';
import '../../theme/app_theme.dart';
import '../../theme/gallery_theme_pack.dart';
import '../../utils/lunar_calendar.dart';

/// 平板全屏电子时钟相册的 5 款统一可切换数字表盘款式。
enum ClockFaceStyle {
  frostedFlip('frosted_flip', '磨砂翻页'),
  cinematicGlass('cinematic_glass', '电影通透'),
  stackedEditorial('stacked_editorial', '画报叠字'),
  dotMatrix('dot_matrix', '镂空点阵'),
  liquidWhisper('liquid_whisper', '玻璃悄悄话');

  const ClockFaceStyle(this.storageValue, this.displayName);

  final String storageValue;
  final String displayName;

  /// 从持久化字符串安全反序列化，未知值回落至默认首款 [frostedFlip]。
  static ClockFaceStyle fromStorage(String? value) {
    final normalized = value?.trim().toLowerCase();
    for (final style in values) {
      if (style.storageValue == normalized) {
        return style;
      }
    }
    return ClockFaceStyle.frostedFlip;
  }

  /// 顺时针循环切换下一款表盘。
  ClockFaceStyle get next => values[(index + 1) % values.length];

  /// 逆时针循环切换上一款表盘。
  ClockFaceStyle get previous =>
      values[(index - 1 + values.length) % values.length];

  /// 从 1 开始的表盘序号（`1..5`）。
  int get oneBasedIndex => index + 1;

  /// 轻提示胶囊用的简洁序号文本，例如 `'1/5'`。
  String get counterLabel => '$oneBasedIndex/${values.length}';
}

/// 电子时钟相册背景照片自动轮播间隔档位。
enum ClockSlideInterval {
  sec15(15, '15秒'),
  sec30(30, '30秒'),
  min1(60, '1分钟'),
  min5(300, '5分钟'),
  paused(0, '固定');

  const ClockSlideInterval(this.seconds, this.displayName);

  final int seconds;
  final String displayName;

  bool get isPaused => seconds <= 0;

  Duration? get duration => isPaused ? null : Duration(seconds: seconds);

  /// 按秒数安全解析轮播档位；`<= 0` 视为固定，其余未知值安全回落 [sec30]。
  static ClockSlideInterval fromSeconds(int seconds) {
    if (seconds <= 0) return ClockSlideInterval.paused;
    for (final interval in values) {
      if (interval.seconds == seconds) {
        return interval;
      }
    }
    return ClockSlideInterval.sec30;
  }

  /// 单击控台胶囊循环切换下一轮播档位。
  ClockSlideInterval get next => values[(index + 1) % values.length];
}

/// 电子时钟相册背景照片来源选项（全部照片 / 心动精选 / 指定相册）。
@immutable
class ClockPhotoSource {
  const ClockPhotoSource({this.filterId, required this.label});

  /// 心动精选特殊筛选 ID；`null` 代表全部照片，其余字符串代表相册 ID。
  static const String favoritesFilterId = '__favorites__';

  static const ClockPhotoSource all = ClockPhotoSource(
    filterId: null,
    label: '全部照片',
  );

  static const ClockPhotoSource favorites = ClockPhotoSource(
    filterId: favoritesFilterId,
    label: '心动精选',
  );

  final String? filterId;
  final String label;

  bool get isAll => filterId == null;
  bool get isFavorites => filterId == favoritesFilterId;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ClockPhotoSource &&
            other.filterId == filterId &&
            other.label == label;
  }

  @override
  int get hashCode => Object.hash(filterId, label);

  @override
  String toString() => 'ClockPhotoSource(filterId: $filterId, label: $label)';
}

/// 公历、星期、离线农历与夜间护眼窗口快照（仅日期或护眼时段跨界时刷新）。
@immutable
class ClockDateSnapshot {
  const ClockDateSnapshot({
    required this.dateKey,
    required this.monthDayText,
    required this.weekdayZh,
    required this.weekdayEnShort,
    required this.lunarText,
    required this.isNightCareWindow,
    required this.anchorDate,
  });

  static const List<String> _weekdaysZh = <String>[
    '',
    '星期一',
    '星期二',
    '星期三',
    '星期四',
    '星期五',
    '星期六',
    '星期日',
  ];

  static const List<String> _weekdaysEnShort = <String>[
    '',
    'MON',
    'TUE',
    'WED',
    'THU',
    'FRI',
    'SAT',
    'SUN',
  ];

  /// 夜间护眼窗口判定：`22:00 ~ 06:30`（含 22:00 与 06:30）。
  static bool isNightCareAt(DateTime now) {
    return now.hour >= 22 ||
        now.hour < 6 ||
        (now.hour == 6 && now.minute <= 30);
  }

  /// 格式化标准公历键 `YYYY.MM.DD`。
  static String formatDateKey(DateTime now) {
    final y = now.year.toString().padLeft(4, '0');
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    return '$y.$m.$d';
  }

  /// 从本地时间构建日期与农历快照，农历超出 1900–2100 范围时优雅回落空串。
  factory ClockDateSnapshot.fromDateTime(DateTime now) {
    final int wd = now.weekday.clamp(1, 7);
    final String lunar = LunarCalendar.solarToLunar(now)?.formatChinese() ?? '';
    return ClockDateSnapshot(
      dateKey: formatDateKey(now),
      monthDayText: '${now.month}月${now.day}日',
      weekdayZh: _weekdaysZh[wd],
      weekdayEnShort: _weekdaysEnShort[wd],
      lunarText: lunar,
      isNightCareWindow: isNightCareAt(now),
      anchorDate: DateTime(now.year, now.month, now.day),
    );
  }

  final String dateKey;
  final String monthDayText;
  final String weekdayZh;
  final String weekdayEnShort;
  final String lunarText;
  final bool isNightCareWindow;
  final DateTime anchorDate;

  /// 完整公历与农历元信息行，例如 `2026.12.07 · 星期一 · 农历十月廿八`。
  String get fullMetaLine => lunarText.isNotEmpty
      ? '$dateKey · $weekdayZh · $lunarText'
      : '$dateKey · $weekdayZh';

  /// 星期与农历组合行，例如 `星期一 · 农历十月廿八`。
  String get weekdayAndLunarLine =>
      lunarText.isNotEmpty ? '$weekdayZh · $lunarText' : weekdayZh;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ClockDateSnapshot &&
            other.dateKey == dateKey &&
            other.monthDayText == monthDayText &&
            other.weekdayZh == weekdayZh &&
            other.weekdayEnShort == weekdayEnShort &&
            other.lunarText == lunarText &&
            other.isNightCareWindow == isNightCareWindow &&
            other.anchorDate == anchorDate;
  }

  @override
  int get hashCode => Object.hash(
    dateKey,
    monthDayText,
    weekdayZh,
    weekdayEnShort,
    lunarText,
    isNightCareWindow,
    anchorDate,
  );

  @override
  String toString() =>
      'ClockDateSnapshot(dateKey: $dateKey, weekdayZh: $weekdayZh, '
      'lunarText: $lunarText, isNightCareWindow: $isNightCareWindow)';
}

/// AI 人脸智能避让与动态渐隐暗角计算结果。
@immutable
class ClockAvoidancePlan {
  const ClockAvoidancePlan({
    required this.clockAlignment,
    required this.photoAlignment,
    required this.topScrimAlpha,
    required this.bottomScrimAlpha,
    required this.isFaceAvoided,
  });

  final Alignment clockAlignment;
  final Alignment photoAlignment;
  final double topScrimAlpha;
  final double bottomScrimAlpha;
  final bool isFaceAvoided;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ClockAvoidancePlan &&
            other.clockAlignment == clockAlignment &&
            other.photoAlignment == photoAlignment &&
            other.topScrimAlpha == topScrimAlpha &&
            other.bottomScrimAlpha == bottomScrimAlpha &&
            other.isFaceAvoided == isFaceAvoided;
  }

  @override
  int get hashCode => Object.hash(
    clockAlignment,
    photoAlignment,
    topScrimAlpha,
    bottomScrimAlpha,
    isFaceAvoided,
  );

  @override
  String toString() =>
      'ClockAvoidancePlan(clockAlignment: $clockAlignment, '
      'photoAlignment: $photoAlignment, topScrimAlpha: $topScrimAlpha, '
      'bottomScrimAlpha: $bottomScrimAlpha, isFaceAvoided: $isFaceAvoided)';
}

/// 全屏桌面时钟相册的主题暗幕色板：
/// 依据全站 [AdaptivePhotoTheme] 派生暖调或冷/中性暗底与高对比高亮色
/// （所有文字与强调色对深底对比度均 `>= 4.5:1`）。
@immutable
class ClockThemePalette {
  const ClockThemePalette({
    required this.backdropTop,
    required this.backdropBottom,
    required this.glassFillTop,
    required this.glassFillBottom,
    required this.glassBorder,
    required this.chipActiveFill,
    required this.chipActiveBorder,
    required this.accentInk,
    required this.textPrimary,
    required this.textSecondary,
    required this.scrimInk,
  });

  /// 暖调默认态（暖炭 + 香槟金，对应晨光奶白与静夜暖炭主题）。
  static const ClockThemePalette warmDefault = ClockThemePalette(
    backdropTop: Color(0xFF28221F),
    backdropBottom: Color(0xFF110F0E),
    glassFillTop: Color(0xA61D1815),
    glassFillBottom: Color(0xBA151210),
    glassBorder: Color(0x2CFFF6EC),
    chipActiveFill: Color(0x4EB38856),
    chipActiveBorder: Color(0x94DEB786),
    accentInk: Color(0xFFE5C496),
    textPrimary: Color(0xF5FFF9F2),
    textSecondary: Color(0xE0F5EFE8),
    scrimInk: Color(0xFF0C0A09),
  );

  /// 海盐云白派生：深海灰蓝暗底 + 柔和冰银高亮。
  static const ClockThemePalette _seaSaltDark = ClockThemePalette(
    backdropTop: Color(0xFF1B2630),
    backdropBottom: Color(0xFF0D141A),
    glassFillTop: Color(0xA614202A),
    glassFillBottom: Color(0xBA0E161E),
    glassBorder: Color(0x2EEAF4FC),
    chipActiveFill: Color(0x52527996),
    chipActiveBorder: Color(0x969FC5DF),
    accentInk: Color(0xFFB7D6EC),
    textPrimary: Color(0xF5F2F8FC),
    textSecondary: Color(0xE0DAE7F2),
    scrimInk: Color(0xFF080E14),
  );

  /// 青瓷浅雾派生：深青黛竹影暗底 + 柔和青雾高亮。
  static const ClockThemePalette _teaHerbDark = ClockThemePalette(
    backdropTop: Color(0xFF1B2720),
    backdropBottom: Color(0xFF0E1511),
    glassFillTop: Color(0xA615211A),
    glassFillBottom: Color(0xBA0F1712),
    glassBorder: Color(0x2EEBF7EE),
    chipActiveFill: Color(0x524F7A5D),
    chipActiveBorder: Color(0x96A4CBB0),
    accentInk: Color(0xFFBBDCC5),
    textPrimary: Color(0xF5F3FAF5),
    textSecondary: Color(0xE0DCEBDF),
    scrimInk: Color(0xFF080E0A),
  );

  /// 月光冷灰派生：美术馆冷岩灰暗底 + 柔和冰银高亮。
  static const ClockThemePalette _porcelainDark = ClockThemePalette(
    backdropTop: Color(0xFF22242A),
    backdropBottom: Color(0xFF111216),
    glassFillTop: Color(0xA61B1D23),
    glassFillBottom: Color(0xBA131419),
    glassBorder: Color(0x2EF2F4FA),
    chipActiveFill: Color(0x52646A7D),
    chipActiveBorder: Color(0x96B6BCCF),
    accentInk: Color(0xFFC8CEDE),
    textPrimary: Color(0xF5F5F6FA),
    textSecondary: Color(0xE0E0E2EC),
    scrimInk: Color(0xFF0A0B0E),
  );

  /// 石墨深灰派生：中性石墨暗底 + 柔和哑银高亮。
  static const ClockThemePalette _graphiteDark = ClockThemePalette(
    backdropTop: Color(0xFF1E1F22),
    backdropBottom: Color(0xFF0E0E10),
    glassFillTop: Color(0xA618181B),
    glassFillBottom: Color(0xBA101013),
    glassBorder: Color(0x2CF2F2F6),
    chipActiveFill: Color(0x5262636B),
    chipActiveBorder: Color(0x96B7B8C2),
    accentInk: Color(0xFFD0D2DA),
    textPrimary: Color(0xF5F5F5F7),
    textSecondary: Color(0xE0DFDFE5),
    scrimInk: Color(0xFF08080A),
  );

  /// 根据全站 [AdaptivePhotoTheme] 派生配套时钟暗幕色板。
  factory ClockThemePalette.fromTheme(AdaptivePhotoTheme theme) {
    final GalleryThemePack pack = theme.pack;
    return switch (pack.id) {
      GalleryThemeId.warmPaper || GalleryThemeId.eveningCinema => warmDefault,
      GalleryThemeId.seaSalt => _seaSaltDark,
      GalleryThemeId.teaHerb => _teaHerbDark,
      GalleryThemeId.porcelain => _porcelainDark,
      GalleryThemeId.graphiteSlate => _graphiteDark,
    };
  }

  final Color backdropTop;
  final Color backdropBottom;
  final Color glassFillTop;
  final Color glassFillBottom;
  final Color glassBorder;
  final Color chipActiveFill;
  final Color chipActiveBorder;
  final Color accentInk;
  final Color textPrimary;
  final Color textSecondary;
  final Color scrimInk;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ClockThemePalette &&
            other.backdropTop == backdropTop &&
            other.backdropBottom == backdropBottom &&
            other.glassFillTop == glassFillTop &&
            other.glassFillBottom == glassFillBottom &&
            other.glassBorder == glassBorder &&
            other.chipActiveFill == chipActiveFill &&
            other.chipActiveBorder == chipActiveBorder &&
            other.accentInk == accentInk &&
            other.textPrimary == textPrimary &&
            other.textSecondary == textSecondary &&
            other.scrimInk == scrimInk;
  }

  @override
  int get hashCode => Object.hash(
    backdropTop,
    backdropBottom,
    glassFillTop,
    glassFillBottom,
    glassBorder,
    chipActiveFill,
    chipActiveBorder,
    accentInk,
    textPrimary,
    textSecondary,
    scrimInk,
  );

  @override
  String toString() =>
      'ClockThemePalette(backdropTop: $backdropTop, accentInk: $accentInk)';
}

/// 5 款表盘共享的只读照片与情感信息展示上下文。
@immutable
class ClockPhotoDisplayContext {
  const ClockPhotoDisplayContext({
    this.photo,
    this.albumTitle = '',
    this.whispers = const <WhisperNote>[],
    this.showAnniversarySubtitle = false,
    this.togetherDays,
    this.nearestAnniversary,
    this.locationCaption = '',
    this.showSeconds = true,
    this.nightCareActive = false,
    this.reduceMotion = false,
    this.isCouplePaired = false,
    this.palette,
  });

  final PhotoItem? photo;
  final String albumTitle;
  final List<WhisperNote> whispers;
  final bool showAnniversarySubtitle;
  final int? togetherDays;
  final ResolvedAnniversary? nearestAnniversary;
  final String locationCaption;
  final bool showSeconds;
  final bool nightCareActive;
  final bool reduceMotion;
  final bool isCouplePaired;
  final ClockThemePalette? palette;

  /// 当前生效的暗幕主题色板；未显式传入时回落暖炭香槟金默认态。
  ClockThemePalette get effectivePalette =>
      palette ?? ClockThemePalette.warmDefault;

  /// 最近纪念日倒数文案：`今天是 XX` / `距XX还有 N 天`；无纪念日返回 `null`。
  String? get anniversaryCountdownLabel {
    final ann = nearestAnniversary;
    if (ann == null) return null;
    final title = ann.item.title.trim();
    if (title.isEmpty) return null;
    if (ann.daysUntil == 0) return '今天是 $title';
    if (ann.daysUntil > 0) return '距$title还有 ${ann.daysUntil} 天';
    return '$title已过 ${-ann.daysUntil} 天';
  }

  /// 相伴天数短文案，已配对双人态显示 `相伴 365 天`，单人态显示 `记录 365 天`；未设置时返回 `null`。
  String? get togetherDaysLabel {
    final days = togetherDays;
    if (days == null || days <= 0) return null;
    return isCouplePaired ? '相伴 $days 天' : '记录 $days 天';
  }

  // The date line takes over one label from the original face.
  int? get footerDays => showAnniversarySubtitle ? null : togetherDays;
  bool get dateShowsCountdown =>
      showAnniversarySubtitle && togetherDaysLabel == null;
  String? get footerCountdown =>
      dateShowsCountdown ? null : anniversaryCountdownLabel;

  /// Append optional context to the existing date line.
  String withAnniversary(String date) {
    if (!showAnniversarySubtitle) return date;
    final suffix = togetherDaysLabel ?? anniversaryCountdownLabel;
    return suffix == null ? date : '$date  ·  $suffix';
  }

  /// 最新一条正文非空的悄悄话；无悄悄话时返回 `null`。
  WhisperNote? get latestWhisper {
    for (int i = whispers.length - 1; i >= 0; i--) {
      final note = whispers[i];
      if (note.text.trim().isNotEmpty) {
        return note;
      }
    }
    return null;
  }

  bool get hasWhisper => latestWhisper != null;

  /// 地点或故事摘要兜底：依次优先 [locationCaption]、照片地点、照片故事文案、相册标题。
  String get effectiveLocationCaption {
    final explicit = locationCaption.trim();
    if (explicit.isNotEmpty) return explicit;
    final photoLoc = photo?.location.trim() ?? '';
    if (photoLoc.isNotEmpty) return photoLoc;
    final photoCaption = photo?.caption.trim() ?? '';
    if (photoCaption.isNotEmpty) return photoCaption;
    return albumTitle.trim();
  }

  /// 夜间护眼时段下时钟主字的柔化不透明度（开启为 `0.64`，日间为 `1.0`）。
  double get clockContentOpacity => nightCareActive ? 0.64 : 1.0;

  /// 组合天数与纪念日/地点的底部轻胶囊摘要；均无数据时返回 `null`。
  String? get companionMetaLine {
    final parts = <String>[];
    final together = togetherDaysLabel;
    if (together != null) {
      parts.add(isCouplePaired ? '♥ $together' : together);
    }
    final ann = anniversaryCountdownLabel;
    if (ann != null) {
      parts.add(ann);
    } else if (parts.isEmpty) {
      final fallback = effectiveLocationCaption;
      if (fallback.isNotEmpty) {
        parts.add(fallback);
      }
    }
    if (parts.isEmpty) return null;
    return parts.join('  |  ');
  }

  ClockPhotoDisplayContext copyWith({
    PhotoItem? photo,
    bool clearPhoto = false,
    String? albumTitle,
    List<WhisperNote>? whispers,
    bool? showAnniversarySubtitle,
    int? togetherDays,
    bool clearTogetherDays = false,
    ResolvedAnniversary? nearestAnniversary,
    bool clearNearestAnniversary = false,
    String? locationCaption,
    bool? showSeconds,
    bool? nightCareActive,
    bool? reduceMotion,
    bool? isCouplePaired,
    ClockThemePalette? palette,
    bool clearPalette = false,
  }) {
    return ClockPhotoDisplayContext(
      photo: clearPhoto ? null : (photo ?? this.photo),
      albumTitle: albumTitle ?? this.albumTitle,
      whispers: whispers ?? this.whispers,
      showAnniversarySubtitle:
          showAnniversarySubtitle ?? this.showAnniversarySubtitle,
      togetherDays: clearTogetherDays
          ? null
          : (togetherDays ?? this.togetherDays),
      nearestAnniversary: clearNearestAnniversary
          ? null
          : (nearestAnniversary ?? this.nearestAnniversary),
      locationCaption: locationCaption ?? this.locationCaption,
      showSeconds: showSeconds ?? this.showSeconds,
      nightCareActive: nightCareActive ?? this.nightCareActive,
      reduceMotion: reduceMotion ?? this.reduceMotion,
      isCouplePaired: isCouplePaired ?? this.isCouplePaired,
      palette: clearPalette ? null : (palette ?? this.palette),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ClockPhotoDisplayContext &&
            other.photo == photo &&
            other.albumTitle == albumTitle &&
            listEquals(other.whispers, whispers) &&
            other.showAnniversarySubtitle == showAnniversarySubtitle &&
            other.togetherDays == togetherDays &&
            other.nearestAnniversary == nearestAnniversary &&
            other.locationCaption == locationCaption &&
            other.showSeconds == showSeconds &&
            other.nightCareActive == nightCareActive &&
            other.reduceMotion == reduceMotion &&
            other.isCouplePaired == isCouplePaired &&
            other.palette == palette;
  }

  @override
  int get hashCode => Object.hash(
    photo,
    albumTitle,
    Object.hashAll(whispers),
    showAnniversarySubtitle,
    togetherDays,
    nearestAnniversary,
    locationCaption,
    showSeconds,
    nightCareActive,
    reduceMotion,
    isCouplePaired,
    palette,
  );
}
