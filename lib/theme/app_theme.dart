import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/haptics_service.dart';
import '../services/photo_palette_extractor.dart';
import 'gallery_theme_pack.dart';
import 'theme_typography.dart';

/// 《与你同框》V4 自适应旗舰相册设计令牌（iOS Liquid Glass × 高定摄影画廊）。
class AppTheme {
  AppTheme._();

  static const Color pageBg = Color(0xFF121110);
  static const Color obsidianDeep = Color(0xFF0C0B0A);
  static const Color cardSurface = Color(0xFFFFFCF8);
  static const Color cardBorder = Color(0x24F5EFE8);

  static const Color textPrimary = Color(0xFFF5EFE8);
  static const Color textSecondary = Color(0xFFABA298);
  static const Color textInkDark = Color(0xFF1F1C19);
  static const Color textInkMuted = Color(0xFF6B635C);

  static const Color accentRose = Color(0xFFB56576);
  static const Color accentRoseGlow = Color(0xFFDDA8B3);
  static const Color accentRoseSoft = Color(0xFFF3E6E8);
  static const Color accentMistBlue = Color(0xFFC4A79B);
  static const Color accentMoonlight = Color(0xFFE8DDD2);
  static const Color accentMistBlueDeep = Color(0xFFB56576);
  static const Color accentGold = Color(0xFFC9A472);
  static const Color dangerRoseLight = Color(0xFFB83B4E);
  static const Color dangerRoseDark = Color(0xFFE57A89);
  static const Color warmScrimDark = Color(0xFF161311);
  static const Color onAccent = Color(0xFFFFFFFF);

  static const Color glassLightFill = Color(0xCCFFFDF9);
  static const Color glassDarkFill = Color(0x94191715);
  static const Color viewerBg = Color(0xFF0E0D0C);
  static const Color viewerFg = Color(0xFFF5EFE8);
  static const Color viewerFgMuted = Color(0xFFAFA69C);

  static const double pageHorizontalPadding = 20.0;
  static const double coverCardRadius = 24.0;
  static const double gridSpacing = 8.0;
  static const double gridTileRadius = 12.0;
  static const double minTapTarget = 48.0;

  static const List<String> serifFallback = ThemeTypography.sansBodyFallback;

  static const TextStyle albumTitleStyle = TextStyle(
    fontFamilyFallback: ThemeTypography.sansBodyFallback,
    fontSize: 32,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.4,
    height: 1.18,
    color: textPrimary,
    fontFeatures: ThemeTypography.tabularFigures,
  );

  static const TextStyle albumDateStyle = TextStyle(
    fontFamilyFallback: ThemeTypography.sansBodyFallback,
    fontSize: 12.5,
    fontWeight: FontWeight.w500,
    letterSpacing: 0.6,
    height: 1.35,
    color: accentGold,
    fontFeatures: ThemeTypography.tabularFigures,
  );

  static const TextStyle eyebrowStyle = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w500,
    letterSpacing: 1.6,
    height: 1.3,
    color: accentGold,
    fontFeatures: ThemeTypography.tabularFigures,
  );

  static const TextStyle editorialNumeralStyle = TextStyle(
    fontFamilyFallback: ThemeTypography.sansBodyFallback,
    fontSize: 36,
    fontWeight: FontWeight.w500,
    letterSpacing: 0.4,
    height: 1.0,
    color: Color(0x88C9A472),
    fontFeatures: ThemeTypography.tabularFigures,
  );

  static const TextStyle chapterTagStyle = TextStyle(
    fontFamilyFallback: ThemeTypography.sansBodyFallback,
    fontSize: 12.5,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.8,
    height: 1.3,
    color: accentGold,
  );

  static const TextStyle chapterQuoteStyle = TextStyle(
    fontFamilyFallback: ThemeTypography.sansBodyFallback,
    fontSize: 15,
    fontWeight: FontWeight.w500,
    letterSpacing: 0.2,
    height: 1.55,
    color: textPrimary,
  );

  static const TextStyle bodyStyle = TextStyle(
    fontFamilyFallback: ThemeTypography.sansBodyFallback,
    fontSize: 14.5,
    fontWeight: FontWeight.w400,
    height: 1.5,
    color: textPrimary,
  );

  static const TextStyle captionLightStyle = TextStyle(
    fontFamilyFallback: ThemeTypography.sansBodyFallback,
    fontSize: 15,
    fontWeight: FontWeight.w400,
    letterSpacing: 0.2,
    height: 1.5,
    color: viewerFg,
  );

  static const TextStyle secondaryMetaStyle = TextStyle(
    fontSize: 12.5,
    fontWeight: FontWeight.w400,
    letterSpacing: 0.3,
    height: 1.35,
    color: textSecondary,
  );

  static ThemeData buildTheme({
    bool isLight = false,
    GalleryThemePack? pack,
  }) {
    final bool effectiveLight = pack != null ? !pack.isDark : isLight;
    final Color effectiveBg = pack?.canvasBase ??
        (effectiveLight ? GalleryThemePack.warmPaper.canvasBase : pageBg);
    final Color effectiveSurface = pack?.cardSurface ??
        (effectiveLight ? cardSurface : const Color(0xFF1C1A18));
    final Color effectiveOnSurface = pack?.textPrimary ??
        (effectiveLight ? textInkDark : textPrimary);
    final Color effectiveSecondaryText = pack?.textSecondary ??
        (effectiveLight ? textInkMuted : textSecondary);
    final Color effectiveAccent = pack?.accent ?? accentRose;
    final Color effectiveOnAccent = pack?.onAccent ?? onAccent;
    final Color effectiveSecondary = pack?.secondaryAccent ?? accentGold;
    final Color effectiveDanger = pack?.dangerColor ??
        (effectiveLight ? dangerRoseLight : dangerRoseDark);
    final Color effectiveBorder = pack?.cardBorder ??
        (effectiveLight
            ? textInkDark.withValues(alpha: 0.14)
            : cardBorder);
    final ColorScheme colorScheme = effectiveLight
        ? ColorScheme.light(
            primary: effectiveAccent,
            onPrimary: effectiveOnAccent,
            surface: effectiveSurface,
            onSurface: effectiveOnSurface,
            secondary: effectiveSecondary,
            onSecondary: effectiveOnAccent,
            error: effectiveDanger,
            onError: onAccent,
          )
        : ColorScheme.dark(
            primary: effectiveAccent,
            onPrimary: effectiveOnAccent,
            surface: effectiveSurface,
            onSurface: effectiveOnSurface,
            secondary: effectiveSecondary,
            onSecondary: obsidianDeep,
            error: effectiveDanger,
            onError: onAccent,
          );

    return ThemeData(
      useMaterial3: true,
      brightness: effectiveLight ? Brightness.light : Brightness.dark,
      scaffoldBackgroundColor: effectiveBg,
      colorScheme: colorScheme,
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: effectiveAccent,
        selectionColor: effectiveAccent.withValues(alpha: 0.24),
        selectionHandleColor: effectiveAccent,
      ),
      inputDecorationTheme: InputDecorationTheme(
        hintStyle: TextStyle(color: effectiveSecondaryText),
        labelStyle: TextStyle(color: effectiveSecondaryText),
        enabledBorder: UnderlineInputBorder(
          borderSide: BorderSide(color: effectiveBorder, width: 0.8),
        ),
        focusedBorder: UnderlineInputBorder(
          borderSide: BorderSide(color: effectiveAccent, width: 1.2),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: effectiveSurface,
        surfaceTintColor: Colors.transparent,
      ),
      timePickerTheme: TimePickerThemeData(
        backgroundColor: effectiveSurface,
        hourMinuteTextColor: effectiveOnSurface,
        dialTextColor: effectiveOnSurface,
        entryModeIconColor: effectiveSecondaryText,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: effectiveOnSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        modalBarrierColor: (pack?.opticalShadowInk ?? Colors.black).withValues(
          alpha: effectiveLight ? 0.34 : 0.42,
        ),
        clipBehavior: Clip.antiAlias,
      ),
    );
  }
}

/// 主题氛围模式：支持智能随图、强制浅色晨光、强制深色暗房。
enum ThemeAtmosphere {
  adaptive('adaptive', '智能随图'),
  morningLight('light', '浅色晨光'),
  velvetDark('dark', '深色暗房');

  const ThemeAtmosphere(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static ThemeAtmosphere fromStorage(String? raw) {
    for (final value in ThemeAtmosphere.values) {
      if (value.storageValue == raw) {
        return value;
      }
    }
    return ThemeAtmosphere.adaptive;
  }
}

/// V4/V5 真·随图自适应明暗动态主题：
/// 根据照片或相册封面的真实像素主色与平均亮度，实时派生清透浅雾或浓郁深邃两套高对比度配色，
/// 并提供高定克制画廊墨黑/暖白控件令牌。
class AdaptivePhotoTheme {
  const AdaptivePhotoTheme({
    required this.surfacePrimary,
    required this.surfaceSecondary,
    required this.accent,
    required this.isLight,
    required this.lightFactor,
    this.themePack,
  });

  final Color surfacePrimary;
  final Color surfaceSecondary;
  final Color accent;
  final bool isLight;
  final double lightFactor;
  final GalleryThemePack? themePack;

  GalleryThemePack get pack =>
      themePack ??
      (isLight ? GalleryThemePack.warmPaper : GalleryThemePack.eveningCinema);

  GalleryThemePack get _lightRefPack =>
      (themePack != null && !themePack!.isDark)
      ? themePack!
      : GalleryThemePack.warmPaper;

  GalleryThemePack get _darkRefPack =>
      (themePack != null && themePack!.isDark)
      ? themePack!
      : GalleryThemePack.eveningCinema;

  Color get canvasBase => Color.lerp(
    _darkRefPack.canvasBase,
    _lightRefPack.canvasBase,
    lightFactor,
  )!;

  Color get controlActiveBg => Color.lerp(
    _darkRefPack.controlActiveBg,
    _lightRefPack.controlActiveBg,
    lightFactor,
  )!;

  Color get controlActiveFg => Color.lerp(
    _darkRefPack.controlActiveFg,
    _lightRefPack.controlActiveFg,
    lightFactor,
  )!;

  Color get cardSurfaceBg => Color.lerp(
    _darkRefPack.cardSurface,
    _lightRefPack.cardSurface,
    lightFactor,
  )!;

  Color get paperFrameBg => Color.lerp(
    _darkRefPack.paperSurface,
    _lightRefPack.paperSurface,
    lightFactor,
  )!;

  Color get cardBorderColor => Color.lerp(
    _darkRefPack.cardBorder,
    _lightRefPack.cardBorder,
    lightFactor,
  )!;

  Color get subtleShadowColor {
    if (shadowStrength <= 0.01) {
      return Colors.transparent;
    }
    final base = Color.lerp(
      _darkRefPack.opticalShadowInk.withValues(alpha: 0.32),
      _lightRefPack.opticalShadowInk.withValues(alpha: 0.11),
      lightFactor,
    )!;
    return base.withValues(alpha: (base.a * shadowStrength).clamp(0.0, 0.72));
  }

  Color get textPrimary => Color.lerp(
    _darkRefPack.textPrimary,
    _lightRefPack.textPrimary,
    lightFactor,
  )!;

  Color get textSecondary => Color.lerp(
    _darkRefPack.textSecondary,
    _lightRefPack.textSecondary,
    lightFactor,
  )!;

  Color get dangerColor => Color.lerp(
    _darkRefPack.dangerColor,
    _lightRefPack.dangerColor,
    lightFactor,
  )!;

  Color get secondaryAccent => Color.lerp(
    _darkRefPack.secondaryAccent,
    _lightRefPack.secondaryAccent,
    lightFactor,
  )!;

  double get cardRadius => pack.cardRadius;
  double get photoRadius => pack.photoRadius;
  double get dockRadius => pack.dockRadius;
  double get controlPillRadius => pack.controlPillRadius;
  bool get usesHardEditorialOutline => pack.usesHardEditorialOutline;
  double get shadowStrength => pack.shadowStrength;
  double get cardBorderWidth => pack.cardBorderWidth;
  Color get topSpecularColor => pack.topSpecularColor;
  List<BoxShadow> opticalCardShadows({
    bool compact = false,
    double elevation = 1.0,
  }) => pack.opticalCardShadows(compact: compact, elevation: elevation);
  bool get showHeaderSeal => pack.showHeaderSeal;
  bool get showHeaderEditorialRule => pack.showHeaderEditorialRule;
  GalleryCategoryIndicatorStyle get categoryIndicatorStyle =>
      pack.categoryIndicatorStyle;
  Color get editorialRuleColor => pack.usesHardEditorialOutline
      ? pack.cardBorder
      : dividerColor;

  Duration effectiveSwitchDuration(BuildContext context) =>
      pack.effectiveSwitchDuration(context);

  Color get accentSoft => accent.withValues(alpha: isLight ? 0.14 : 0.22);

  Color get onAccent {
    if (themePack != null && accent == themePack!.accent) {
      return themePack!.onAccent;
    }
    return accent.computeLuminance() > 0.32
        ? const Color(0xFF181614)
        : Colors.white;
  }

  Color get glassFill => Color.lerp(
    _darkRefPack.glassFill,
    _lightRefPack.glassFill,
    lightFactor,
  )!;

  Color get glassFillElevated => Color.lerp(
    _darkRefPack.glassFillElevated,
    _lightRefPack.glassFillElevated,
    lightFactor,
  )!;

  Color get dividerColor => usesHardEditorialOutline
      ? pack.cardBorder.withValues(alpha: 0.45)
      : (isLight
          ? AppTheme.textInkDark.withValues(alpha: 0.10)
          : Colors.white.withValues(alpha: 0.14));

  Color get photoShadowColor => shadowStrength <= 0.01
      ? Colors.transparent
      : (isLight
          ? pack.opticalShadowInk.withValues(
              alpha: (0.14 * shadowStrength).clamp(0.0, 0.36),
            )
          : pack.opticalShadowInk.withValues(alpha: 0.44));

  Color get photoAmbientGlowColor => shadowStrength <= 0.01
      ? Colors.transparent
      : surfacePrimary.withValues(
          alpha: (isLight ? 0.14 : 0.24) * shadowStrength.clamp(0.0, 1.0),
        );

  Color get innerHighlightColor =>
      Colors.white.withValues(alpha: isLight ? 0.72 : 0.24);

  Brightness get statusBarIconBrightness =>
      isLight ? Brightness.dark : Brightness.light;

  VelvetSilkPalette toSilkPalette() => VelvetSilkPalette(
    primary: surfacePrimary,
    secondary: surfaceSecondary,
    highlight: accent,
  );

  static const AdaptivePhotoTheme fallbackDark = AdaptivePhotoTheme(
    surfacePrimary: Color(0xFF171615),
    surfaceSecondary: Color(0xFF2D2A27),
    accent: Color(0xFFC9A97E),
    isLight: false,
    lightFactor: 0.0,
    themePack: GalleryThemePack.eveningCinema,
  );

  static const AdaptivePhotoTheme fallbackLight = AdaptivePhotoTheme(
    surfacePrimary: Color(0xFFF7F5F0),
    surfaceSecondary: Color(0xFFEFECE6),
    accent: Color(0xFF7B5F4E),
    isLight: true,
    lightFactor: 1.0,
    themePack: GalleryThemePack.warmPaper,
  );

  /// V7.1 主题底座派生：以五维深度主题莫兰迪自然色为纯净基底，按开关叠加极轻封面余韵微光。
  factory AdaptivePhotoTheme.fromGalleryTheme({
    required GalleryThemeId themeId,
    PhotoItem? photo,
    bool ambientTintEnabled = true,
  }) {
    final pack = GalleryThemePack.of(themeId);
    final isLight = !pack.isDark;
    if (!ambientTintEnabled || photo == null) {
      return AdaptivePhotoTheme(
        surfacePrimary: pack.canvasBase,
        surfaceSecondary: pack.surfaceSecondary,
        accent: pack.accent,
        isLight: isLight,
        lightFactor: isLight ? 1.0 : 0.0,
        themePack: pack,
      );
    }

    final cached = PhotoPaletteExtractor.cachedFor(photo.assetPath);
    final Color rawPrimary = cached != null
        ? _parseHex(cached.primaryHex, photo.primaryAuraColor)
        : photo.primaryAuraColor;
    final Color rawSecondary = cached != null
        ? _parseHex(cached.secondaryHex, photo.secondaryAuraColor)
        : photo.secondaryAuraColor;
    final Color safePrimary = _adjustSurface(rawPrimary, isLight: isLight);
    final Color safeSecondary = _adjustSurface(rawSecondary, isLight: isLight);

    // 极轻封面余韵微光：浅色最多混入 6%，暗色最多混入 12%，严格守护 5 套画布独立色阶层次
    final double tintWeight = isLight ? 0.06 : 0.12;
    return AdaptivePhotoTheme(
      surfacePrimary: Color.lerp(pack.canvasBase, safePrimary, tintWeight)!,
      surfaceSecondary: Color.lerp(
        pack.surfaceSecondary,
        safeSecondary,
        tintWeight + 0.03,
      )!,
      accent: pack.accent,
      isLight: isLight,
      lightFactor: isLight ? 1.0 : 0.0,
      themePack: pack,
    );
  }

  factory AdaptivePhotoTheme.fromAlbumWithPack(
    AlbumModel album, {
    required GalleryThemeId themeId,
    bool ambientTintEnabled = true,
  }) {
    return AdaptivePhotoTheme.fromGalleryTheme(
      themeId: themeId,
      photo: album.coverPhotoOrNull,
      ambientTintEnabled: ambientTintEnabled,
    );
  }

  factory AdaptivePhotoTheme.fromPhoto(
    PhotoItem photo, {
    ThemeAtmosphere atmosphere = ThemeAtmosphere.adaptive,
    GalleryThemePack? themePack,
  }) {
    final cached = PhotoPaletteExtractor.cachedFor(photo.assetPath);
    final Color rawPrimary = cached != null
        ? _parseHex(cached.primaryHex, photo.primaryAuraColor)
        : photo.primaryAuraColor;
    final Color rawSecondary = cached != null
        ? _parseHex(cached.secondaryHex, photo.secondaryAuraColor)
        : photo.secondaryAuraColor;
    final Color rawAccent = cached != null
        ? _parseHex(cached.highlightHex, photo.highlightAuraColor)
        : photo.highlightAuraColor;
    final bool photoIsLight =
        cached?.isLight ?? photo.isLightTone ?? _defaultIsLight(photo);

    final bool targetLight = switch (atmosphere) {
      ThemeAtmosphere.adaptive => photoIsLight,
      ThemeAtmosphere.morningLight => true,
      ThemeAtmosphere.velvetDark => false,
    };

    return AdaptivePhotoTheme(
      surfacePrimary: _adjustSurface(rawPrimary, isLight: targetLight),
      surfaceSecondary: _adjustSurface(rawSecondary, isLight: targetLight),
      accent: _adjustAccent(rawAccent, isLight: targetLight),
      isLight: targetLight,
      lightFactor: targetLight ? 1.0 : 0.0,
      themePack: themePack,
    );
  }

  factory AdaptivePhotoTheme.fromAlbum(
    AlbumModel album, {
    ThemeAtmosphere atmosphere = ThemeAtmosphere.adaptive,
  }) {
    final cover = album.coverPhotoOrNull;
    if (cover == null) {
      return atmosphere == ThemeAtmosphere.morningLight
          ? fallbackLight
          : fallbackDark;
    }
    return AdaptivePhotoTheme.fromPhoto(cover, atmosphere: atmosphere);
  }

  static AdaptivePhotoTheme forAlbumProgress(
    AlbumModel album,
    double progress, {
    ThemeAtmosphere atmosphere = ThemeAtmosphere.adaptive,
  }) {
    if (album.photos.isEmpty) {
      return atmosphere == ThemeAtmosphere.morningLight
          ? fallbackLight
          : fallbackDark;
    }
    final scaled =
        (progress.isNaN ? 0.0 : progress.clamp(0.0, 1.0)) *
        (album.photos.length - 1);
    return forAlbumPage(album, scaled, atmosphere: atmosphere);
  }

  static AdaptivePhotoTheme forAlbumPage(
    AlbumModel album,
    double page, {
    ThemeAtmosphere atmosphere = ThemeAtmosphere.adaptive,
  }) {
    if (album.photos.isEmpty) {
      return atmosphere == ThemeAtmosphere.morningLight
          ? fallbackLight
          : fallbackDark;
    }
    final clamped =
        (page.isNaN ? 0.0 : page).clamp(0.0, (album.photos.length - 1).toDouble());
    final idx = clamped.floor();
    final nextIdx = (idx + 1).clamp(0, album.photos.length - 1);
    final t = clamped - idx;
    return lerp(
      AdaptivePhotoTheme.fromPhoto(album.photos[idx], atmosphere: atmosphere),
      AdaptivePhotoTheme.fromPhoto(
        album.photos[nextIdx],
        atmosphere: atmosphere,
      ),
      t,
    );
  }

  static AdaptivePhotoTheme lerp(
    AdaptivePhotoTheme a,
    AdaptivePhotoTheme b,
    double t,
  ) {
    final v = t.isNaN ? 0.0 : t.clamp(0.0, 1.0);
    final lf = a.lightFactor + (b.lightFactor - a.lightFactor) * v;
    return AdaptivePhotoTheme(
      surfacePrimary: Color.lerp(a.surfacePrimary, b.surfacePrimary, v)!,
      surfaceSecondary: Color.lerp(a.surfaceSecondary, b.surfaceSecondary, v)!,
      accent: Color.lerp(a.accent, b.accent, v)!,
      isLight: lf >= 0.5,
      lightFactor: lf,
      themePack: (a.themePack == null && b.themePack == null)
          ? null
          : GalleryThemePack.lerp(a.pack, b.pack, v),
    );
  }

  static bool _defaultIsLight(PhotoItem photo) {
    final pLum = photo.primaryAuraColor.computeLuminance();
    if (pLum >= 0.36) return true;
    final ambientLum = photo.ambientColor.computeLuminance();
    // 对内置白天晴景先给温和自适应初始判断，随后异步 Pixel 取色会覆盖为精确值
    return ambientLum >= 0.72 &&
        photo.id != 'photo_08' &&
        photo.id != 'photo_09';
  }

  static Color _adjustSurface(Color color, {required bool isLight}) {
    return PhotoPaletteExtractor.tuneSurfaceColor(color, isLight: isLight);
  }

  static Color _adjustAccent(Color color, {required bool isLight}) {
    return PhotoPaletteExtractor.tuneAccentColor(color, isLight: isLight);
  }

  static Color _parseHex(String hex, Color fallback) {
    final cleaned = hex.replaceFirst('#', '').trim();
    if (cleaned.length == 6) {
      final value = int.tryParse('FF$cleaned', radix: 16);
      if (value != null) return Color(value);
    }
    return fallback;
  }
}

/// 兼容 V3 `SilkShaderCanvas` 与渐变组件的丝绸色板封装。
class VelvetSilkPalette {
  const VelvetSilkPalette({
    required this.primary,
    required this.secondary,
    required this.highlight,
  });

  final Color primary;
  final Color secondary;
  final Color highlight;

  factory VelvetSilkPalette.fromPhoto(PhotoItem photo) {
    final theme = AdaptivePhotoTheme.fromPhoto(photo);
    return theme.toSilkPalette();
  }

  factory VelvetSilkPalette.clampVelvet({
    required Color primary,
    required Color secondary,
    required Color highlight,
  }) {
    final safe = AuraPalette.velvetSafe(
      primary: primary,
      secondary: secondary,
      highlight: highlight,
    );
    return VelvetSilkPalette(
      primary: safe.primary,
      secondary: safe.secondary,
      highlight: safe.highlight,
    );
  }

  static VelvetSilkPalette lerp(
    VelvetSilkPalette a,
    VelvetSilkPalette b,
    double t,
  ) {
    final clamped = t.clamp(0.0, 1.0);
    return VelvetSilkPalette(
      primary: Color.lerp(a.primary, b.primary, clamped) ?? a.primary,
      secondary: Color.lerp(a.secondary, b.secondary, clamped) ?? a.secondary,
      highlight: Color.lerp(a.highlight, b.highlight, clamped) ?? a.highlight,
    );
  }

  static VelvetSilkPalette forProgress(AlbumModel album, double progress) =>
      AdaptivePhotoTheme.forAlbumProgress(album, progress).toSilkPalette();

  static VelvetSilkPalette forPage(AlbumModel album, double page) =>
      AdaptivePhotoTheme.forAlbumPage(album, page).toSilkPalette();
}

/// 胶片型号读取辅助。
class FilmExifHelper {
  FilmExifHelper._();

  static String tagFor(PhotoItem photo) => photo.displayExifTag;
}

/// 前端精密震动安全桥接：统一转发至后端 HapticsService。
class V3HapticsBridge {
  V3HapticsBridge._();

  static Future<void> trigger(String cue) {
    final mapped = switch (cue) {
      'glass_switch' => HapticCue.glassSwitch,
      'magnetic_snap' => HapticCue.magneticSnap,
      'sparkle_charge' => HapticCue.sparkleCharge,
      'polaroid_drop' => HapticCue.polaroidDrop,
      _ => HapticCue.lightTap,
    };
    return HapticsService.instance.trigger(mapped);
  }
}
