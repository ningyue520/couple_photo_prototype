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
    final Color effectiveOnDanger = pack?.onDanger ??
        (effectiveLight ? onAccent : obsidianDeep);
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
            onError: effectiveOnDanger,
          )
        : ColorScheme.dark(
            primary: effectiveAccent,
            onPrimary: effectiveOnAccent,
            surface: effectiveSurface,
            onSurface: effectiveOnSurface,
            secondary: effectiveSecondary,
            onSecondary: obsidianDeep,
            error: effectiveDanger,
            onError: effectiveOnDanger,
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
        // 仅保留轻量默认 border，绝不在主题层覆写 enabledBorder/focusedBorder，
        // 确保局部声明的 InputBorder.none 或 OutlineInputBorder 在全站 100% 生效不被下划线顶出。
        border: UnderlineInputBorder(
          borderSide: BorderSide(color: effectiveBorder, width: 0.8),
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

  /// 当存在与当前 `lightFactor` 一致的 `themePack`（含 `GalleryThemePack.lerp`
  /// 连续过渡中间态）时，直接读取已插值色板，消除二次插值与 0.5 处的 refPack 闪烁。
  bool get _hasAlignedPack =>
      themePack != null &&
      !((lightFactor <= 0.001 && !themePack!.isDark) ||
          (lightFactor >= 0.999 && themePack!.isDark));

  GalleryThemePack get _lightRefPack =>
      (themePack != null && !themePack!.isDark)
      ? themePack!
      : GalleryThemePack.warmPaper;

  GalleryThemePack get _darkRefPack =>
      (themePack != null && themePack!.isDark)
      ? themePack!
      : GalleryThemePack.eveningCinema;

  Color get canvasBase => _hasAlignedPack
      ? themePack!.canvasBase
      : Color.lerp(_darkRefPack.canvasBase, _lightRefPack.canvasBase, lightFactor)!;

  Color get controlActiveBg => _hasAlignedPack
      ? themePack!.controlActiveBg
      : Color.lerp(
          _darkRefPack.controlActiveBg,
          _lightRefPack.controlActiveBg,
          lightFactor,
        )!;

  Color get controlActiveFg => _hasAlignedPack
      ? themePack!.controlActiveFg
      : Color.lerp(
          _darkRefPack.controlActiveFg,
          _lightRefPack.controlActiveFg,
          lightFactor,
        )!;

  Color get cardSurfaceBg => _hasAlignedPack
      ? themePack!.cardSurface
      : Color.lerp(
          _darkRefPack.cardSurface,
          _lightRefPack.cardSurface,
          lightFactor,
        )!;

  Color get paperFrameBg => _hasAlignedPack
      ? themePack!.paperSurface
      : Color.lerp(
          _darkRefPack.paperSurface,
          _lightRefPack.paperSurface,
          lightFactor,
        )!;

  Color get cardBorderColor => _hasAlignedPack
      ? themePack!.cardBorder
      : Color.lerp(
          _darkRefPack.cardBorder,
          _lightRefPack.cardBorder,
          lightFactor,
        )!;

  Color get subtleShadowColor {
    if (shadowStrength <= 0.01) {
      return Colors.transparent;
    }
    final double lf = lightFactor.clamp(0.0, 1.0);
    final Color ink = _hasAlignedPack
        ? themePack!.opticalShadowInk
        : Color.lerp(
            _darkRefPack.opticalShadowInk,
            _lightRefPack.opticalShadowInk,
            lf,
          )!;
    final double baseAlpha = 0.32 + (0.11 - 0.32) * lf;
    return ink.withValues(alpha: (baseAlpha * shadowStrength).clamp(0.0, 0.72));
  }

  Color get textPrimary => _hasAlignedPack
      ? themePack!.textPrimary
      : Color.lerp(
          _darkRefPack.textPrimary,
          _lightRefPack.textPrimary,
          lightFactor,
        )!;

  Color get textSecondary => _hasAlignedPack
      ? themePack!.textSecondary
      : Color.lerp(
          _darkRefPack.textSecondary,
          _lightRefPack.textSecondary,
          lightFactor,
        )!;

  /// Input hints remain readable on their field surface in high contrast.
  Color inputHint(double alpha) => GalleryThemePack.highContrastEnabled
      ? textSecondary
      : textSecondary.withValues(alpha: alpha);
  Color get dangerColor => _hasAlignedPack
      ? themePack!.dangerColor
      : Color.lerp(
          _darkRefPack.dangerColor,
          _lightRefPack.dangerColor,
          lightFactor,
        )!;

  Color get onDanger => _hasAlignedPack
      ? themePack!.onDanger
      : (dangerColor.computeLuminance() > 0.34
          ? const Color(0xFF181614)
          : Colors.white);

  /// 6 套主题全色阶达标（>= 4.92:1）的语义成功色（同步在线、安全验证、已保存等）。
  Color get successColor => _hasAlignedPack
      ? themePack!.successColor
      : Color.lerp(
          _darkRefPack.successColor,
          _lightRefPack.successColor,
          lightFactor,
        )!;

  /// `successColor` 实心按钮/徽章上的高对比前景色（>= 7.1:1）。
  Color get onSuccess => _hasAlignedPack
      ? themePack!.onSuccess
      : Color.lerp(
          _darkRefPack.onSuccess,
          _lightRefPack.onSuccess,
          lightFactor,
        )!;

  /// 6 套主题全色阶达标（>= 5.16:1）的暖金语义墨色（情侣空间徽章、纪念日、精选标等，替代浅色不可读的 `AppTheme.accentGold`）。
  Color get warmGoldInk => _hasAlignedPack
      ? themePack!.warmGoldInk
      : Color.lerp(
          _darkRefPack.warmGoldInk,
          _lightRefPack.warmGoldInk,
          lightFactor,
        )!;

  /// `warmGoldInk` 实心徽章/按钮上的高对比前景色（>= 6.3:1）。
  Color get onWarmGold => _hasAlignedPack
      ? themePack!.onWarmGold
      : Color.lerp(
          _darkRefPack.onWarmGold,
          _lightRefPack.onWarmGold,
          lightFactor,
        )!;

  /// 6 套主题全色阶达标（>= 5.14:1）的玫瑰情感语义墨色（心动收藏、纪念标签等）。
  Color get roseInk => _hasAlignedPack
      ? themePack!.roseInk
      : Color.lerp(_darkRefPack.roseInk, _lightRefPack.roseInk, lightFactor)!;

  /// `roseInk` 实心徽章/按钮上的高对比前景色（>= 6.3:1）。
  Color get onRose => _hasAlignedPack
      ? themePack!.onRose
      : Color.lerp(_darkRefPack.onRose, _lightRefPack.onRose, lightFactor)!;

  /// 6 套主题全色阶达标（>= 4.92:1）的琥珀提示/星标语义墨色（警告横幅、离线提示、时间胶囊高亮）。
  Color get amberInk => _hasAlignedPack
      ? themePack!.amberInk
      : Color.lerp(_darkRefPack.amberInk, _lightRefPack.amberInk, lightFactor)!;

  Color get secondaryAccent => _hasAlignedPack
      ? themePack!.secondaryAccent
      : Color.lerp(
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

  Color get accentSoft {
    final double lf = lightFactor.clamp(0.0, 1.0);
    return accent.withValues(alpha: 0.22 + (0.14 - 0.22) * lf);
  }

  Color get onAccent {
    if (_hasAlignedPack && accent == themePack!.accent) {
      return themePack!.onAccent;
    }
    return accent.computeLuminance() > 0.32
        ? const Color(0xFF181614)
        : Colors.white;
  }

  Color get glassFill => _hasAlignedPack
      ? themePack!.glassFill
      : Color.lerp(
          _darkRefPack.glassFill,
          _lightRefPack.glassFill,
          lightFactor,
        )!;

  Color get glassFillElevated => _hasAlignedPack
      ? themePack!.glassFillElevated
      : Color.lerp(
          _darkRefPack.glassFillElevated,
          _lightRefPack.glassFillElevated,
          lightFactor,
        )!;

  /// V7.0 语义前景色：深色半透遮罩/暗底胶囊上的高对比前景色（替代散落 `Colors.white`）。
  Color get onScrim => Colors.white;

  /// V7.0 语义次前景色：深色半透遮罩/暗底胶囊上的次级说明色。
  Color get onScrimMuted => Colors.white.withValues(alpha: 0.78);

  /// V7.0 语义阴影墨色透传（替代散落 `Colors.black`）。
  Color get opticalShadowInk => pack.opticalShadowInk;

  /// V7.0 语义深色柔罩底色。
  Color get scrimSurface =>
      pack.opticalShadowInk.withValues(alpha: isLight ? 0.62 : 0.72);

  /// 6 套主题长虹毛玻璃竖纹锁幕语义色板（支持连续明暗插值）。
  GalleryFlutedVeilColors get flutedVeilColors {
    final double lf = lightFactor.isFinite
        ? lightFactor.clamp(0.0, 1.0)
        : (isLight ? 1.0 : 0.0);
    if ((lf >= 0.999 && !pack.isDark) || (lf <= 0.001 && pack.isDark)) {
      return pack.flutedVeilColors;
    }
    final GalleryFlutedVeilColors lightColors = !pack.isDark
        ? pack.flutedVeilColors
        : GalleryThemePack.warmPaper.flutedVeilColors;
    final GalleryFlutedVeilColors darkColors = pack.isDark
        ? pack.flutedVeilColors
        : GalleryThemePack.eveningCinema.flutedVeilColors;
    return GalleryFlutedVeilColors.lerp(darkColors, lightColors, lf);
  }

  Color get dividerColor {
    if (usesHardEditorialOutline) {
      return pack.cardBorder.withValues(alpha: 0.45);
    }
    final double lf = lightFactor.clamp(0.0, 1.0);
    return Color.lerp(
      Colors.white.withValues(alpha: 0.08),
      AppTheme.textInkDark.withValues(alpha: 0.10),
      lf,
    )!;
  }

  Color get photoShadowColor {
    if (shadowStrength <= 0.01) {
      return Colors.transparent;
    }
    final double lf = lightFactor.clamp(0.0, 1.0);
    final double lightAlpha = (0.14 * shadowStrength).clamp(0.0, 0.36);
    final double alpha = 0.44 + (lightAlpha - 0.44) * lf;
    return pack.opticalShadowInk.withValues(alpha: alpha.clamp(0.0, 0.65));
  }

  Color get photoAmbientGlowColor {
    if (shadowStrength <= 0.01) {
      return Colors.transparent;
    }
    final double lf = lightFactor.clamp(0.0, 1.0);
    final double baseAlpha = 0.24 + (0.14 - 0.24) * lf;
    return surfacePrimary.withValues(
      alpha: baseAlpha * shadowStrength.clamp(0.0, 1.0),
    );
  }

  Color get innerHighlightColor {
    final double lf = lightFactor.clamp(0.0, 1.0);
    return Colors.white.withValues(alpha: 0.24 + (0.72 - 0.24) * lf);
  }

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

/// 6 套 `GalleryThemePack` 长虹毛玻璃竖纹锁幕专属低饱和语义色板令牌。
@immutable
class GalleryFlutedVeilColors {
  const GalleryFlutedVeilColors({
    required this.baseColor,
    required this.amberGlow,
    required this.seaSaltMist,
    required this.grooveInk,
    required this.specularColor,
    required this.lightFactor,
  });

  final Color baseColor;
  final Color amberGlow;
  final Color seaSaltMist;
  final Color grooveInk;
  final Color specularColor;
  final double lightFactor;

  static GalleryFlutedVeilColors forThemeId(GalleryThemeId id) => switch (id) {
    // 晨光奶白：高明度暖白晨雾 + 温润浅暖琥珀 + 轻冷海盐雾气
    GalleryThemeId.warmPaper => const GalleryFlutedVeilColors(
      baseColor: Color(0xFFF6F3ED),
      amberGlow: Color(0xFFDFCCB7),
      seaSaltMist: Color(0xFFD4DFE7),
      grooveInk: Color(0xFFAAA096),
      specularColor: Color(0xFFFFFFFF),
      lightFactor: 1.0,
    ),
    // 海盐云白：冰雾清透长虹玻璃 + 柔和海盐蓝灰 + 晨光暖琥珀
    GalleryThemeId.seaSalt => const GalleryFlutedVeilColors(
      baseColor: Color(0xFFF0F4F7),
      amberGlow: Color(0xFFE3D5C3),
      seaSaltMist: Color(0xFFD0DCE5),
      grooveInk: Color(0xFF93A3B0),
      specularColor: Color(0xFFFFFFFF),
      lightFactor: 1.0,
    ),
    // 青瓷浅雾：浅竹清透雾底 + 清润青瓷海盐 + 轻茶暖琥珀
    GalleryThemeId.teaHerb => const GalleryFlutedVeilColors(
      baseColor: Color(0xFFF1F4EF),
      amberGlow: Color(0xFFE2D4BE),
      seaSaltMist: Color(0xFFD1E0DA),
      grooveInk: Color(0xFF96A59A),
      specularColor: Color(0xFFFFFFFF),
      lightFactor: 1.0,
    ),
    // 月光冷灰：美术馆极简冷灰长虹隔断 + 柔和海盐冷雾 + 暖米琥珀
    GalleryThemeId.porcelain => const GalleryFlutedVeilColors(
      baseColor: Color(0xFFF1F2F4),
      amberGlow: Color(0xFFE2D6CA),
      seaSaltMist: Color(0xFFD3DBE6),
      grooveInk: Color(0xFF989BA5),
      specularColor: Color(0xFFFFFFFF),
      lightFactor: 1.0,
    ),
    // 静夜暖炭：深暖炭静谧暗室基底 + 温润焦糖暖琥珀 + 沉静海盐蓝灰雾气
    GalleryThemeId.eveningCinema => const GalleryFlutedVeilColors(
      baseColor: Color(0xFF171514),
      amberGlow: Color(0xFF8F6540),
      seaSaltMist: Color(0xFF4F606E),
      grooveInk: Color(0xFF0C0B0A),
      specularColor: Color(0xFFEDE6DC),
      lightFactor: 0.0,
    ),
    // 石墨深灰：中性暗房哑灰基底 + 冷润海盐蓝灰 + 温润暖灰琥珀
    GalleryThemeId.graphiteSlate => const GalleryFlutedVeilColors(
      baseColor: Color(0xFF151618),
      amberGlow: Color(0xFF7A634E),
      seaSaltMist: Color(0xFF4A5A6A),
      grooveInk: Color(0xFF0A0B0D),
      specularColor: Color(0xFFE8EBF2),
      lightFactor: 0.0,
    ),
  };

  static GalleryFlutedVeilColors lerp(
    GalleryFlutedVeilColors a,
    GalleryFlutedVeilColors b,
    double t,
  ) {
    final double v = t.isNaN ? 0.0 : t.clamp(0.0, 1.0);
    if (v <= 0.0005) return a;
    if (v >= 0.9995) return b;
    return GalleryFlutedVeilColors(
      baseColor: Color.lerp(a.baseColor, b.baseColor, v) ?? a.baseColor,
      amberGlow: Color.lerp(a.amberGlow, b.amberGlow, v) ?? a.amberGlow,
      seaSaltMist: Color.lerp(a.seaSaltMist, b.seaSaltMist, v) ?? a.seaSaltMist,
      grooveInk: Color.lerp(a.grooveInk, b.grooveInk, v) ?? a.grooveInk,
      specularColor:
          Color.lerp(a.specularColor, b.specularColor, v) ?? a.specularColor,
      lightFactor: a.lightFactor + (b.lightFactor - a.lightFactor) * v,
    );
  }
}

/// 为 [GalleryThemePack] 收口长虹毛玻璃与 V7.0 语义色令牌。
extension GalleryThemePackSemanticTokens on GalleryThemePack {
  GalleryFlutedVeilColors get flutedVeilColors =>
      GalleryFlutedVeilColors.forThemeId(id);

  Color get onScrim => Colors.white;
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
      'heart_bloom' => HapticCue.sparkleCharge,
      'polaroid_drop' => HapticCue.polaroidDrop,
      _ => HapticCue.lightTap,
    };
    return HapticsService.instance.trigger(mapped);
  }
}
