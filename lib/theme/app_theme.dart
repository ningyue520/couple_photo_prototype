import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/haptics_service.dart';

/// 《与你同框》V3 流光丝绸高定画册设计令牌（Apple Music 动态丝绸 × 杂志策展排印）。
class AppTheme {
  AppTheme._();

  // 深丝绒流光基底与高反差雾白/香槟金文字体系
  static const Color pageBg = Color(0xFF141116);
  static const Color obsidianDeep = Color(0xFF0E0B10);
  static const Color cardSurface = Color(0xFFFAF5F2);
  static const Color cardBorder = Color(0x28FAF5F2);

  static const Color textPrimary = Color(0xFFFAF5F2);
  static const Color textSecondary = Color(0xFFC4BAC0);
  static const Color textInkDark = Color(0xFF231C20);
  static const Color textInkMuted = Color(0xFF6B5D65);

  static const Color accentRose = Color(0xFFA84E68);
  static const Color accentRoseGlow = Color(0xFFDF8FA3);
  static const Color accentRoseSoft = Color(0xFFF3E4E9);
  static const Color accentGold = Color(0xFFE2B887);
  static const Color onAccent = Color(0xFFFFFFFF);

  // 液态光学玻璃填充与全屏色板
  static const Color glassLightFill = Color(0x24FAF5F2);
  static const Color glassDarkFill = Color(0x781B161E);
  static const Color viewerBg = Color(0xFF120F14);
  static const Color viewerFg = Color(0xFFFAF5F2);
  static const Color viewerFgMuted = Color(0xFFBDB2B8);

  // 布局与触控常量
  static const double pageHorizontalPadding = 22.0;
  static const double coverCardRadius = 24.0;
  static const double gridSpacing = 8.0;
  static const double gridTileRadius = 10.0;
  static const double minTapTarget = 48.0;

  // 轻量衬线字体回退链
  static const List<String> serifFallback = <String>[
    'Noto Serif SC',
    'Source Han Serif SC',
    'Songti SC',
    'STSong',
    'SimSun',
    'serif',
  ];

  // 杂志级刊头大标题（34sp 雾白细衬线）
  static const TextStyle albumTitleStyle = TextStyle(
    fontFamily: 'serif',
    fontFamilyFallback: serifFallback,
    fontSize: 34,
    fontWeight: FontWeight.w400,
    letterSpacing: 1.8,
    height: 1.18,
    color: textPrimary,
  );

  static const TextStyle albumDateStyle = TextStyle(
    fontFamily: 'serif',
    fontFamilyFallback: serifFallback,
    fontSize: 12.5,
    fontWeight: FontWeight.w400,
    letterSpacing: 1.6,
    height: 1.35,
    color: accentGold,
  );

  static const TextStyle eyebrowStyle = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w500,
    letterSpacing: 2.2,
    height: 1.3,
    color: accentGold,
  );

  static const TextStyle editorialNumeralStyle = TextStyle(
    fontFamily: 'serif',
    fontFamilyFallback: serifFallback,
    fontSize: 44,
    fontWeight: FontWeight.w300,
    letterSpacing: 1.0,
    height: 1.0,
    color: Color(0x66E2B887),
  );

  static const TextStyle chapterTagStyle = TextStyle(
    fontFamily: 'serif',
    fontFamilyFallback: serifFallback,
    fontSize: 12.5,
    fontWeight: FontWeight.w500,
    letterSpacing: 2.0,
    height: 1.3,
    color: accentGold,
  );

  static const TextStyle chapterQuoteStyle = TextStyle(
    fontFamily: 'serif',
    fontFamilyFallback: serifFallback,
    fontSize: 15,
    fontWeight: FontWeight.w400,
    letterSpacing: 0.6,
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
    letterSpacing: 0.4,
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
        surface: Color(0xFF1C1720),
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

/// V3 丝绸流光色盘（前端对比度安全桥接器，兼容任何版本 PhotoItem）。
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
    final aura = photo.velvetAura;
    return VelvetSilkPalette(
      primary: aura.primary,
      secondary: aura.secondary,
      highlight: aura.highlight,
    );
  }

  /// 将主辅底色 HSL 明度钳制在 [0.16, 0.28]，保证雾白与香槟金细衬线字永远清晰锐利。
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

  static VelvetSilkPalette forProgress(AlbumModel album, double progress) {
    final aura = album.auraAtProgress(progress);
    return VelvetSilkPalette(
      primary: aura.primary,
      secondary: aura.secondary,
      highlight: aura.highlight,
    );
  }

  static VelvetSilkPalette forPage(AlbumModel album, double page) {
    final aura = album.auraAtPage(page);
    return VelvetSilkPalette(
      primary: aura.primary,
      secondary: aura.secondary,
      highlight: aura.highlight,
    );
  }
}

/// 胶片型号读取辅助（直接复用后端 PhotoItem.exifTag）。
class FilmExifHelper {
  FilmExifHelper._();

  static String tagFor(PhotoItem photo) => photo.exifTag;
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
