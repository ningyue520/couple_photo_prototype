import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/haptics_service.dart';
import '../services/photo_palette_extractor.dart';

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

  static const List<String> serifFallback = <String>[
    'Noto Serif SC',
    'Source Han Serif SC',
    'Songti SC',
    'STSong',
    'SimSun',
    'serif',
  ];

  static const TextStyle albumTitleStyle = TextStyle(
    fontFamily: 'serif',
    fontFamilyFallback: serifFallback,
    fontSize: 32,
    fontWeight: FontWeight.w400,
    letterSpacing: 1.6,
    height: 1.18,
    color: textPrimary,
  );

  static const TextStyle albumDateStyle = TextStyle(
    fontFamily: 'serif',
    fontFamilyFallback: serifFallback,
    fontSize: 12.5,
    fontWeight: FontWeight.w400,
    letterSpacing: 1.5,
    height: 1.35,
    color: accentGold,
  );

  static const TextStyle eyebrowStyle = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w500,
    letterSpacing: 2.0,
    height: 1.3,
    color: accentGold,
  );

  static const TextStyle editorialNumeralStyle = TextStyle(
    fontFamily: 'serif',
    fontFamilyFallback: serifFallback,
    fontSize: 36,
    fontWeight: FontWeight.w300,
    letterSpacing: 1.0,
    height: 1.0,
    color: Color(0x88C9A472),
  );

  static const TextStyle chapterTagStyle = TextStyle(
    fontFamily: 'serif',
    fontFamilyFallback: serifFallback,
    fontSize: 12.5,
    fontWeight: FontWeight.w500,
    letterSpacing: 1.8,
    height: 1.3,
    color: accentGold,
  );

  static const TextStyle chapterQuoteStyle = TextStyle(
    fontFamily: 'serif',
    fontFamilyFallback: serifFallback,
    fontSize: 15,
    fontWeight: FontWeight.w400,
    letterSpacing: 0.5,
    height: 1.55,
    color: textPrimary,
  );

  static const TextStyle bodyStyle = TextStyle(
    fontSize: 14.5,
    fontWeight: FontWeight.w400,
    height: 1.5,
    color: textPrimary,
  );

  static const TextStyle captionLightStyle = TextStyle(
    fontFamily: 'serif',
    fontFamilyFallback: serifFallback,
    fontSize: 15,
    fontWeight: FontWeight.w400,
    letterSpacing: 0.5,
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

  static ThemeData buildTheme() {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      scaffoldBackgroundColor: pageBg,
      colorScheme: const ColorScheme.dark(
        primary: accentRose,
        onPrimary: onAccent,
        surface: Color(0xFF1C1A18),
        onSurface: textPrimary,
        secondary: accentGold,
        onSecondary: obsidianDeep,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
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
  });

  final Color surfacePrimary;
  final Color surfaceSecondary;
  final Color accent;
  final bool isLight;
  final double lightFactor;

  Color get canvasBase => Color.lerp(
    const Color(0xFF121110),
    const Color(0xFFFAF7F2),
    lightFactor,
  )!;

  Color get controlActiveBg => Color.lerp(
    const Color(0xFFF5EFE8),
    const Color(0xFF221E1B),
    lightFactor,
  )!;

  Color get controlActiveFg => Color.lerp(
    const Color(0xFF161412),
    const Color(0xFFFAF7F2),
    lightFactor,
  )!;

  Color get cardSurfaceBg => Color.lerp(
    const Color(0xD61C1A18),
    const Color(0xF5FFFCF8),
    lightFactor,
  )!;

  Color get paperFrameBg => Color.lerp(
    const Color(0xFF1E1B18),
    const Color(0xFFFFFCF8),
    lightFactor,
  )!;

  Color get cardBorderColor => Color.lerp(
    const Color(0x1FF5EFE8),
    const Color(0x18211C18),
    lightFactor,
  )!;

  Color get subtleShadowColor => Color.lerp(
    const Color(0x52000000),
    const Color(0x16211C18),
    lightFactor,
  )!;

  Color get textPrimary =>
      Color.lerp(AppTheme.textPrimary, AppTheme.textInkDark, lightFactor)!;

  Color get textSecondary =>
      Color.lerp(AppTheme.textSecondary, AppTheme.textInkMuted, lightFactor)!;

  Color get accentSoft => accent.withValues(alpha: isLight ? 0.14 : 0.22);

  Color get onAccent =>
      accent.computeLuminance() > 0.45 ? AppTheme.textInkDark : Colors.white;

  Color get glassFill => Color.lerp(
    const Color(0x94191715),
    const Color(0xCCFFFDF9),
    lightFactor,
  )!;

  Color get glassFillElevated => Color.lerp(
    const Color(0xE6201D1A),
    const Color(0xF2FCF9F4),
    lightFactor,
  )!;

  Color get dividerColor => isLight
      ? AppTheme.textInkDark.withValues(alpha: 0.09)
      : Colors.white.withValues(alpha: 0.12);

  Color get photoShadowColor => isLight
      ? const Color(0x20211C18)
      : Colors.black.withValues(alpha: 0.50);

  Color get photoAmbientGlowColor => surfacePrimary.withValues(
    alpha: isLight ? 0.14 : 0.24,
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
    surfacePrimary: Color(0xFF1F1C19),
    surfaceSecondary: Color(0xFF26201E),
    accent: Color(0xFFDDA8B3),
    isLight: false,
    lightFactor: 0.0,
  );

  static const AdaptivePhotoTheme fallbackLight = AdaptivePhotoTheme(
    surfacePrimary: Color(0xFFF6F1EA),
    surfaceSecondary: Color(0xFFEFE8DF),
    accent: Color(0xFFB56576),
    isLight: true,
    lightFactor: 1.0,
  );

  factory AdaptivePhotoTheme.fromPhoto(
    PhotoItem photo, {
    ThemeAtmosphere atmosphere = ThemeAtmosphere.adaptive,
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

    if (cached != null && targetLight == cached.isLight) {
      return _buildFromColors(
        primary: _adjustSurface(rawPrimary, isLight: targetLight),
        secondary: _adjustSurface(rawSecondary, isLight: targetLight),
        accent: _adjustAccent(rawAccent, isLight: targetLight),
        isLight: targetLight,
      );
    }

    return _buildFromColors(
      primary: _adjustSurface(rawPrimary, isLight: targetLight),
      secondary: _adjustSurface(rawSecondary, isLight: targetLight),
      accent: _adjustAccent(rawAccent, isLight: targetLight),
      isLight: targetLight,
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
    );
  }

  static AdaptivePhotoTheme _buildFromColors({
    required Color primary,
    required Color secondary,
    required Color accent,
    required bool isLight,
  }) {
    return AdaptivePhotoTheme(
      surfacePrimary: primary,
      surfaceSecondary: secondary,
      accent: accent,
      isLight: isLight,
      lightFactor: isLight ? 1.0 : 0.0,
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
