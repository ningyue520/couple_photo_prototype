import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';

/// 图库主题、昼夜随光调度与 V10 体验偏好纯逻辑模块。
///
/// 职责：
/// - 统一托管主题包选择、日夜定时边界解析与平台亮度切换；
/// - 承载 V10 新增的开场仪式策略、段落缩放微声效、看图双击缩放、多任务模糊防窥与暗室扣桌锁偏好；
/// - 全部 JSON 字段保持 100% 向下兼容（V10 新增字段仅非默认值或非空时序列化）。
@immutable
class LibraryThemePreferences {
  const LibraryThemePreferences({
    this.themeAtmosphere = ThemeAtmosphere.adaptive,
    this.galleryTheme = GalleryThemeId.warmPaper,
    this.lastLightGalleryTheme = GalleryThemeId.warmPaper,
    this.themeScheduleMode = ThemeScheduleMode.manual,
    this.dayThemeId = GalleryThemeId.warmPaper,
    this.nightThemeId = GalleryThemeId.eveningCinema,
    this.dayStartMinutes = ThemeScheduleResolver.defaultDayStartMinutes,
    this.nightStartMinutes = ThemeScheduleResolver.defaultNightStartMinutes,
    this.ambientTintEnabled = true,
    this.hasSeenIntro = false,
    this.motionSoundEnabled = false,
    this.spaceSaverEnabled = false,
    this.dismissedCapsuleDate,
    this.alwaysShowIntroRitual = false,
    this.lastAnniversaryIntroDate,
    this.pinchDetentSoundEnabled = true,
    this.viewerDoubleTapZooms = true,
    this.privacyRecentsBlurEnabled = false,
    this.highContrastTextEnabled = false,
    this.vaultFaceDownLockEnabled = true,
    this.clockFaceStyleId = defaultClockFaceStyleId,
    this.clockShowSeconds = defaultClockShowSeconds,
    this.clockAnniversaryEnabled = false,
    this.clockChargingAutoEnabled = false,
    this.clockAvoidFaceEnabled = defaultClockAvoidFaceEnabled,
    this.clockSlideIntervalSeconds = defaultClockSlideIntervalSeconds,
    this.clockAlbumFilterId,
  });

  static const String defaultClockFaceStyleId = 'frosted_flip';
  static const bool defaultClockShowSeconds = true;
  static const bool defaultClockAvoidFaceEnabled = true;
  static const int defaultClockSlideIntervalSeconds = 30;
  static const String clockFavoritesFilterId = '__favorites__';

  static const Set<String> validClockFaceStyleIds = <String>{
    'frosted_flip',
    'cinematic_glass',
    'stacked_editorial',
    'dot_matrix',
    'liquid_whisper',
  };

  static const Set<int> validClockSlideIntervals = <int>{0, 15, 30, 60, 300};

  /// 规范化表盘款式持久化 ID，非法或空串回落至默认首款。
  static String normalizeClockFaceStyleId(String? raw) {
    final normalized = raw?.trim().toLowerCase() ?? '';
    return validClockFaceStyleIds.contains(normalized)
        ? normalized
        : defaultClockFaceStyleId;
  }

  /// 规范化背景照片自动轮播秒数档位，`<= 0` 归零（固定），未知正整数回落默认 30 秒。
  static int normalizeClockSlideIntervalSeconds(int? raw) {
    if (raw == null) return defaultClockSlideIntervalSeconds;
    if (raw <= 0) return 0;
    return validClockSlideIntervals.contains(raw)
        ? raw
        : defaultClockSlideIntervalSeconds;
  }

  /// 规范化桌面时钟相册来源 ID，空白串归 `null`（全部照片）。
  static String? normalizeClockAlbumFilterId(String? raw) {
    final trimmed = raw?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  final ThemeAtmosphere themeAtmosphere;
  final GalleryThemeId galleryTheme;
  final GalleryThemeId lastLightGalleryTheme;
  final ThemeScheduleMode themeScheduleMode;
  final GalleryThemeId dayThemeId;
  final GalleryThemeId nightThemeId;
  final int dayStartMinutes;
  final int nightStartMinutes;
  final bool ambientTintEnabled;
  final bool hasSeenIntro;
  final bool motionSoundEnabled;
  final bool spaceSaverEnabled;
  final String? dismissedCapsuleDate;

  // V10 体验精修偏好
  final bool alwaysShowIntroRitual;
  final String? lastAnniversaryIntroDate;
  final bool pinchDetentSoundEnabled;
  final bool viewerDoubleTapZooms;
  final bool privacyRecentsBlurEnabled;
  final bool highContrastTextEnabled;
  final bool vaultFaceDownLockEnabled;

  // V11.8 平板全屏电子时钟相册偏好
  final String clockFaceStyleId;
  final bool clockShowSeconds;
  final bool clockAnniversaryEnabled;
  final bool clockChargingAutoEnabled;
  final bool clockAvoidFaceEnabled;
  final int clockSlideIntervalSeconds;
  final String? clockAlbumFilterId;

  /// 解析当前有效主题包 ID（统一汇总手动固定、跟随系统与定时昼夜策略）。
  GalleryThemeId effectiveGalleryTheme({
    required bool isSystemDark,
    DateTime? now,
  }) {
    final currentTime = now ?? DateTime.now();
    final currentMinutes = currentTime.hour * 60 + currentTime.minute;
    return ThemeScheduleResolver.resolve(
      mode: themeScheduleMode,
      manualThemeId: galleryTheme,
      dayThemeId: dayThemeId,
      nightThemeId: nightThemeId,
      isSystemDark: isSystemDark,
      currentMinutesOfDay: currentMinutes,
      dayStartMinutes: dayStartMinutes,
      nightStartMinutes: nightStartMinutes,
    );
  }

  /// 判断今日是否应因纪念日而自动触发一次开场仪式（同一公历日仅自动展示一次）。
  bool shouldShowAnniversaryIntroToday({
    required bool hasAnniversaryToday,
    DateTime? now,
  }) {
    if (!hasAnniversaryToday) return false;
    final todayKey = formatDateKey(now ?? DateTime.now());
    return lastAnniversaryIntroDate != todayKey;
  }

  /// 标记今日纪念日开场仪式已展示。
  LibraryThemePreferences markAnniversaryIntroShownToday([DateTime? now]) {
    final todayKey = formatDateKey(now ?? DateTime.now());
    if (lastAnniversaryIntroDate == todayKey) return this;
    return copyWith(lastAnniversaryIntroDate: todayKey);
  }

  LibraryThemePreferences withThemeScheduleMode(ThemeScheduleMode mode) {
    if (themeScheduleMode == mode) return this;
    return copyWith(themeScheduleMode: mode);
  }

  LibraryThemePreferences withDayThemeId(GalleryThemeId id) {
    final normalized = ThemeScheduleResolver.normalizeDayTheme(id);
    if (dayThemeId == normalized && lastLightGalleryTheme == normalized) {
      return this;
    }
    return copyWith(
      dayThemeId: normalized,
      lastLightGalleryTheme: normalized,
    );
  }

  LibraryThemePreferences withNightThemeId(GalleryThemeId id) {
    final normalized = ThemeScheduleResolver.normalizeNightTheme(id);
    if (nightThemeId == normalized) return this;
    return copyWith(nightThemeId: normalized);
  }

  LibraryThemePreferences withThemeScheduleMinutes({
    int? dayStartMinutes,
    int? nightStartMinutes,
  }) {
    final nextDay = dayStartMinutes == null
        ? this.dayStartMinutes
        : ThemeScheduleResolver.normalizeMinutesOfDay(
            dayStartMinutes,
            fallback: this.dayStartMinutes,
          );
    final nextNight = nightStartMinutes == null
        ? this.nightStartMinutes
        : ThemeScheduleResolver.normalizeMinutesOfDay(
            nightStartMinutes,
            fallback: this.nightStartMinutes,
          );
    if (this.dayStartMinutes == nextDay &&
        this.nightStartMinutes == nextNight) {
      return this;
    }
    return copyWith(dayStartMinutes: nextDay, nightStartMinutes: nextNight);
  }

  LibraryThemePreferences withThemeAtmosphere(ThemeAtmosphere mode) {
    if (themeAtmosphere == mode &&
        themeScheduleMode == ThemeScheduleMode.manual) {
      return this;
    }
    var nextGalleryTheme = galleryTheme;
    var nextLastLight = lastLightGalleryTheme;
    if (mode == ThemeAtmosphere.velvetDark) {
      if (!galleryTheme.isDark) {
        nextLastLight = galleryTheme;
        nextGalleryTheme = nightThemeId;
      }
    } else if ((mode == ThemeAtmosphere.morningLight ||
            mode == ThemeAtmosphere.adaptive) &&
        galleryTheme.isDark) {
      nextGalleryTheme = lastLightGalleryTheme;
    }
    return copyWith(
      themeAtmosphere: mode,
      themeScheduleMode: ThemeScheduleMode.manual,
      galleryTheme: nextGalleryTheme,
      lastLightGalleryTheme: nextLastLight,
    );
  }

  LibraryThemePreferences withGalleryTheme(GalleryThemeId id) {
    final nextAtmosphere = id.isDark
        ? ThemeAtmosphere.velvetDark
        : ThemeAtmosphere.morningLight;
    final nextDayTheme = id.isDark ? dayThemeId : id;
    final nextNightTheme = id.isDark ? id : nightThemeId;
    if (galleryTheme == id &&
        themeAtmosphere == nextAtmosphere &&
        themeScheduleMode == ThemeScheduleMode.manual &&
        dayThemeId == nextDayTheme &&
        nightThemeId == nextNightTheme) {
      return this;
    }
    return copyWith(
      galleryTheme: id,
      lastLightGalleryTheme: id.isDark ? lastLightGalleryTheme : id,
      dayThemeId: nextDayTheme,
      nightThemeId: nextNightTheme,
      themeAtmosphere: nextAtmosphere,
      themeScheduleMode: ThemeScheduleMode.manual,
    );
  }

  ThemeAtmosphere nextCycledAtmosphere() => switch (themeAtmosphere) {
    ThemeAtmosphere.adaptive => ThemeAtmosphere.morningLight,
    ThemeAtmosphere.morningLight => ThemeAtmosphere.velvetDark,
    ThemeAtmosphere.velvetDark => ThemeAtmosphere.adaptive,
  };

  LibraryThemePreferences copyWith({
    ThemeAtmosphere? themeAtmosphere,
    GalleryThemeId? galleryTheme,
    GalleryThemeId? lastLightGalleryTheme,
    ThemeScheduleMode? themeScheduleMode,
    GalleryThemeId? dayThemeId,
    GalleryThemeId? nightThemeId,
    int? dayStartMinutes,
    int? nightStartMinutes,
    bool? ambientTintEnabled,
    bool? hasSeenIntro,
    bool? motionSoundEnabled,
    bool? spaceSaverEnabled,
    String? dismissedCapsuleDate,
    bool clearDismissedCapsuleDate = false,
    bool? alwaysShowIntroRitual,
    String? lastAnniversaryIntroDate,
    bool clearLastAnniversaryIntroDate = false,
    bool? pinchDetentSoundEnabled,
    bool? viewerDoubleTapZooms,
    bool? privacyRecentsBlurEnabled,
    bool? highContrastTextEnabled,
    bool? vaultFaceDownLockEnabled,
    String? clockFaceStyleId,
    bool? clockShowSeconds,
    bool? clockAnniversaryEnabled,
    bool? clockChargingAutoEnabled,
    bool? clockAvoidFaceEnabled,
    int? clockSlideIntervalSeconds,
    String? clockAlbumFilterId,
    bool clearClockAlbumFilterId = false,
  }) {
    final nextClockFaceStyleId = normalizeClockFaceStyleId(
      clockFaceStyleId ?? this.clockFaceStyleId,
    );
    final nextClockSlideIntervalSeconds = normalizeClockSlideIntervalSeconds(
      clockSlideIntervalSeconds ?? this.clockSlideIntervalSeconds,
    );
    final nextClockAlbumFilterId = clearClockAlbumFilterId
        ? null
        : normalizeClockAlbumFilterId(
            clockAlbumFilterId ?? this.clockAlbumFilterId,
          );
    return LibraryThemePreferences(
      themeAtmosphere: themeAtmosphere ?? this.themeAtmosphere,
      galleryTheme: galleryTheme ?? this.galleryTheme,
      lastLightGalleryTheme:
          lastLightGalleryTheme ?? this.lastLightGalleryTheme,
      themeScheduleMode: themeScheduleMode ?? this.themeScheduleMode,
      dayThemeId: dayThemeId ?? this.dayThemeId,
      nightThemeId: nightThemeId ?? this.nightThemeId,
      dayStartMinutes: dayStartMinutes ?? this.dayStartMinutes,
      nightStartMinutes: nightStartMinutes ?? this.nightStartMinutes,
      ambientTintEnabled: ambientTintEnabled ?? this.ambientTintEnabled,
      hasSeenIntro: hasSeenIntro ?? this.hasSeenIntro,
      motionSoundEnabled: motionSoundEnabled ?? this.motionSoundEnabled,
      spaceSaverEnabled: spaceSaverEnabled ?? this.spaceSaverEnabled,
      dismissedCapsuleDate: clearDismissedCapsuleDate
          ? null
          : (dismissedCapsuleDate ?? this.dismissedCapsuleDate),
      alwaysShowIntroRitual:
          alwaysShowIntroRitual ?? this.alwaysShowIntroRitual,
      lastAnniversaryIntroDate: clearLastAnniversaryIntroDate
          ? null
          : (lastAnniversaryIntroDate ?? this.lastAnniversaryIntroDate),
      pinchDetentSoundEnabled:
          pinchDetentSoundEnabled ?? this.pinchDetentSoundEnabled,
      viewerDoubleTapZooms: viewerDoubleTapZooms ?? this.viewerDoubleTapZooms,
      privacyRecentsBlurEnabled:
          privacyRecentsBlurEnabled ?? this.privacyRecentsBlurEnabled,
      highContrastTextEnabled:
          highContrastTextEnabled ?? this.highContrastTextEnabled,
      vaultFaceDownLockEnabled:
          vaultFaceDownLockEnabled ?? this.vaultFaceDownLockEnabled,
      clockFaceStyleId: nextClockFaceStyleId,
      clockShowSeconds: clockShowSeconds ?? this.clockShowSeconds,
      clockAnniversaryEnabled: clockAnniversaryEnabled ?? this.clockAnniversaryEnabled,
      clockChargingAutoEnabled: clockChargingAutoEnabled ?? this.clockChargingAutoEnabled,
      clockAvoidFaceEnabled:
          clockAvoidFaceEnabled ?? this.clockAvoidFaceEnabled,
      clockSlideIntervalSeconds: nextClockSlideIntervalSeconds,
      clockAlbumFilterId: nextClockAlbumFilterId,
    );
  }

  /// 生成持久化 JSON 字段（保留全部历史字段，V10/V11.8 新偏好仅非默认或非空时落盘）。
  Map<String, dynamic> toJsonFields() {
    final safeClockFaceStyleId = normalizeClockFaceStyleId(clockFaceStyleId);
    final safeClockSlideInterval = normalizeClockSlideIntervalSeconds(
      clockSlideIntervalSeconds,
    );
    final safeClockAlbumFilterId = normalizeClockAlbumFilterId(
      clockAlbumFilterId,
    );
    return <String, dynamic>{
      'themeAtmosphere': themeAtmosphere.storageValue,
      'galleryTheme': galleryTheme.storageValue,
      'themeScheduleMode': themeScheduleMode.storageValue,
      'dayThemeId': dayThemeId.storageValue,
      'nightThemeId': nightThemeId.storageValue,
      'dayStartMinutes': dayStartMinutes,
      'nightStartMinutes': nightStartMinutes,
      'ambientTintEnabled': ambientTintEnabled,
      'hasSeenIntro': hasSeenIntro,
      'motionSoundEnabled': motionSoundEnabled,
      'spaceSaverEnabled': spaceSaverEnabled,
      'dismissedCapsuleDate': ?dismissedCapsuleDate,
      if (alwaysShowIntroRitual) 'alwaysShowIntroRitual': true,
      if (lastAnniversaryIntroDate != null &&
          lastAnniversaryIntroDate!.trim().isNotEmpty)
        'lastAnniversaryIntroDate': lastAnniversaryIntroDate!.trim(),
      if (!pinchDetentSoundEnabled) 'pinchDetentSoundEnabled': false,
      if (!viewerDoubleTapZooms) 'viewerDoubleTapZooms': false,
      if (privacyRecentsBlurEnabled) 'privacyRecentsBlurEnabled': true,
      if (highContrastTextEnabled) 'highContrastTextEnabled': true,
      if (!vaultFaceDownLockEnabled) 'vaultFaceDownLockEnabled': false,
      if (safeClockFaceStyleId != defaultClockFaceStyleId)
        'clockFaceStyleId': safeClockFaceStyleId,
      if (clockShowSeconds != defaultClockShowSeconds)
        'clockShowSeconds': clockShowSeconds,
      if (clockAnniversaryEnabled) 'clockAnniversaryEnabled': true,
      if (clockChargingAutoEnabled) 'clockChargingAutoEnabled': true,
      if (clockAvoidFaceEnabled != defaultClockAvoidFaceEnabled)
        'clockAvoidFaceEnabled': clockAvoidFaceEnabled,
      if (safeClockSlideInterval != defaultClockSlideIntervalSeconds)
        'clockSlideIntervalSeconds': safeClockSlideInterval,
      'clockAlbumFilterId': ?safeClockAlbumFilterId,
    };
  }

  /// 从持久化 JSON 反序列化，缺失字段平滑回落默认配置。
  static LibraryThemePreferences fromJson(
    Map<String, dynamic> decoded, {
    bool preserveHasSeenIntro = false,
  }) {
    var themeAtmosphere = ThemeAtmosphere.adaptive;
    var galleryTheme = GalleryThemeId.warmPaper;
    var lastLightGalleryTheme = GalleryThemeId.warmPaper;
    var themeScheduleMode = ThemeScheduleMode.manual;
    var dayThemeId = GalleryThemeId.warmPaper;
    var nightThemeId = GalleryThemeId.eveningCinema;
    var dayStartMinutes = ThemeScheduleResolver.defaultDayStartMinutes;
    var nightStartMinutes = ThemeScheduleResolver.defaultNightStartMinutes;
    var ambientTintEnabled = true;
    var motionSoundEnabled = false;
    var spaceSaverEnabled = false;
    String? dismissedCapsuleDate;

    final savedAtmosphere = decoded['themeAtmosphere'];
    if (savedAtmosphere is String) {
      themeAtmosphere = ThemeAtmosphere.fromStorage(savedAtmosphere);
    }
    final savedGalleryTheme = decoded['galleryTheme'];
    if (savedGalleryTheme is String) {
      galleryTheme = GalleryThemeId.fromStorage(savedGalleryTheme);
      if (!galleryTheme.isDark) {
        lastLightGalleryTheme = galleryTheme;
        dayThemeId = galleryTheme;
      } else {
        nightThemeId = galleryTheme;
      }
    } else if (themeAtmosphere == ThemeAtmosphere.velvetDark) {
      galleryTheme = GalleryThemeId.eveningCinema;
    }
    final savedScheduleMode = decoded['themeScheduleMode'];
    if (savedScheduleMode is String) {
      themeScheduleMode = ThemeScheduleMode.fromStorage(savedScheduleMode);
    }
    final savedDayTheme = decoded['dayThemeId'];
    if (savedDayTheme is String) {
      dayThemeId = ThemeScheduleResolver.normalizeDayTheme(
        GalleryThemeId.fromStorage(savedDayTheme),
      );
      lastLightGalleryTheme = dayThemeId;
    }
    final savedNightTheme = decoded['nightThemeId'];
    if (savedNightTheme is String) {
      nightThemeId = ThemeScheduleResolver.normalizeNightTheme(
        GalleryThemeId.fromStorage(savedNightTheme),
      );
    }
    final savedDayStartMinutes = decoded['dayStartMinutes'];
    if (savedDayStartMinutes is num && savedDayStartMinutes.isFinite) {
      dayStartMinutes = ThemeScheduleResolver.normalizeMinutesOfDay(
        savedDayStartMinutes.toInt(),
        fallback: ThemeScheduleResolver.defaultDayStartMinutes,
      );
    }
    final savedNightStartMinutes = decoded['nightStartMinutes'];
    if (savedNightStartMinutes is num && savedNightStartMinutes.isFinite) {
      nightStartMinutes = ThemeScheduleResolver.normalizeMinutesOfDay(
        savedNightStartMinutes.toInt(),
        fallback: ThemeScheduleResolver.defaultNightStartMinutes,
      );
    }
    final savedAmbientTint = decoded['ambientTintEnabled'];
    if (savedAmbientTint is bool) {
      ambientTintEnabled = savedAmbientTint;
    }
    final savedMotionSound = decoded['motionSoundEnabled'];
    if (savedMotionSound is bool) {
      motionSoundEnabled = savedMotionSound;
    }
    final savedSpaceSaver = decoded['spaceSaverEnabled'];
    if (savedSpaceSaver is bool) {
      spaceSaverEnabled = savedSpaceSaver;
    }
    final savedDismissedCapsuleDate = decoded['dismissedCapsuleDate'];
    if (savedDismissedCapsuleDate is String &&
        savedDismissedCapsuleDate.trim().isNotEmpty) {
      dismissedCapsuleDate = savedDismissedCapsuleDate.trim();
    }
    final hasSeenIntro = preserveHasSeenIntro || decoded['hasSeenIntro'] == true;

    final alwaysShowIntroRitual = decoded['alwaysShowIntroRitual'] is bool
        ? decoded['alwaysShowIntroRitual'] as bool
        : false;
    final rawLastAnnivIntro = decoded['lastAnniversaryIntroDate'];
    final lastAnniversaryIntroDate =
        rawLastAnnivIntro is String && rawLastAnnivIntro.trim().isNotEmpty
        ? rawLastAnnivIntro.trim()
        : null;
    final pinchDetentSoundEnabled = decoded['pinchDetentSoundEnabled'] is bool
        ? decoded['pinchDetentSoundEnabled'] as bool
        : true;
    final viewerDoubleTapZooms = decoded['viewerDoubleTapZooms'] is bool
        ? decoded['viewerDoubleTapZooms'] as bool
        : true;
    final privacyRecentsBlurEnabled =
        decoded['privacyRecentsBlurEnabled'] is bool
        ? decoded['privacyRecentsBlurEnabled'] as bool
        : false;
    final vaultFaceDownLockEnabled = decoded['vaultFaceDownLockEnabled'] is bool
        ? decoded['vaultFaceDownLockEnabled'] as bool
        : true;
    final rawClockFaceStyleId = decoded['clockFaceStyleId'];
    final clockFaceStyleId = normalizeClockFaceStyleId(
      rawClockFaceStyleId is String ? rawClockFaceStyleId : null,
    );
    final clockShowSeconds = decoded['clockShowSeconds'] is bool
        ? decoded['clockShowSeconds'] as bool
        : defaultClockShowSeconds;
    final clockAvoidFaceEnabled = decoded['clockAvoidFaceEnabled'] is bool
        ? decoded['clockAvoidFaceEnabled'] as bool
        : defaultClockAvoidFaceEnabled;
    final rawClockSlideInterval = decoded['clockSlideIntervalSeconds'];
    final int clockSlideIntervalSeconds =
        rawClockSlideInterval is num && rawClockSlideInterval.isFinite
        ? normalizeClockSlideIntervalSeconds(rawClockSlideInterval.toInt())
        : defaultClockSlideIntervalSeconds;
    final rawClockAlbumFilterId = decoded['clockAlbumFilterId'];
    final clockAlbumFilterId = normalizeClockAlbumFilterId(
      rawClockAlbumFilterId is String ? rawClockAlbumFilterId : null,
    );

    return LibraryThemePreferences(
      themeAtmosphere: themeAtmosphere,
      galleryTheme: galleryTheme,
      lastLightGalleryTheme: lastLightGalleryTheme,
      themeScheduleMode: themeScheduleMode,
      dayThemeId: dayThemeId,
      nightThemeId: nightThemeId,
      dayStartMinutes: dayStartMinutes,
      nightStartMinutes: nightStartMinutes,
      ambientTintEnabled: ambientTintEnabled,
      hasSeenIntro: hasSeenIntro,
      motionSoundEnabled: motionSoundEnabled,
      spaceSaverEnabled: spaceSaverEnabled,
      dismissedCapsuleDate: dismissedCapsuleDate,
      alwaysShowIntroRitual: alwaysShowIntroRitual,
      lastAnniversaryIntroDate: lastAnniversaryIntroDate,
      pinchDetentSoundEnabled: pinchDetentSoundEnabled,
      viewerDoubleTapZooms: viewerDoubleTapZooms,
      privacyRecentsBlurEnabled: privacyRecentsBlurEnabled,
      highContrastTextEnabled: decoded['highContrastTextEnabled'] == true,
      vaultFaceDownLockEnabled: vaultFaceDownLockEnabled,
      clockFaceStyleId: clockFaceStyleId,
      clockShowSeconds: clockShowSeconds,
      clockAnniversaryEnabled: decoded['clockAnniversaryEnabled'] == true,
      clockChargingAutoEnabled: decoded['clockChargingAutoEnabled'] == true,
      clockAvoidFaceEnabled: clockAvoidFaceEnabled,
      clockSlideIntervalSeconds: clockSlideIntervalSeconds,
      clockAlbumFilterId: clockAlbumFilterId,
    );
  }

  static String formatDateKey(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y.$m.$d';
  }
}
