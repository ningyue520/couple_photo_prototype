import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';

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
    final preset = _photoPresets[photo.id];
    if (preset != null) {
      return preset;
    }
    return VelvetSilkPalette.clampVelvet(
      primary: photo.ambientColor,
      secondary: Color.lerp(photo.ambientColor, const Color(0xFF243B4A), 0.55)!,
      highlight: AppTheme.accentGold,
    );
  }

  /// 将主辅底色 HSL 明度钳制在 [0.16, 0.28]，保证雾白与香槟金细衬线字永远清晰锐利。
  factory VelvetSilkPalette.clampVelvet({
    required Color primary,
    required Color secondary,
    required Color highlight,
  }) {
    Color safeDark(Color c) {
      final hsl = HSLColor.fromColor(c);
      return hsl
          .withLightness(hsl.lightness.clamp(0.16, 0.28))
          .withSaturation(hsl.saturation.clamp(0.18, 0.52))
          .toColor();
    }

    return VelvetSilkPalette(
      primary: safeDark(primary),
      secondary: safeDark(secondary),
      highlight: highlight,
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
    if (album.photos.isEmpty) {
      return const VelvetSilkPalette(
        primary: Color(0xFF4A332D),
        secondary: Color(0xFF243B4A),
        highlight: AppTheme.accentGold,
      );
    }
    final scaled = progress.clamp(0.0, 1.0) * (album.photos.length - 1);
    return forPage(album, scaled);
  }

  static VelvetSilkPalette forPage(AlbumModel album, double page) {
    if (album.photos.isEmpty) {
      return const VelvetSilkPalette(
        primary: Color(0xFF4A332D),
        secondary: Color(0xFF243B4A),
        highlight: AppTheme.accentGold,
      );
    }
    final clamped = page.clamp(0.0, (album.photos.length - 1).toDouble());
    final idx = clamped.floor();
    final nextIdx = (idx + 1).clamp(0, album.photos.length - 1);
    final t = clamped - idx;
    return lerp(
      VelvetSilkPalette.fromPhoto(album.photos[idx]),
      VelvetSilkPalette.fromPhoto(album.photos[nextIdx]),
      t,
    );
  }

  static const Map<String, VelvetSilkPalette> _photoPresets =
      <String, VelvetSilkPalette>{
    'photo_01': VelvetSilkPalette(
      primary: Color(0xFF4A332D),
      secondary: Color(0xFF243B4A),
      highlight: Color(0xFFE0B488),
    ),
    'photo_02': VelvetSilkPalette(
      primary: Color(0xFF523526),
      secondary: Color(0xFF2F424D),
      highlight: Color(0xFFF0B982),
    ),
    'photo_03': VelvetSilkPalette(
      primary: Color(0xFF1F3947),
      secondary: Color(0xFF3A4652),
      highlight: Color(0xFF9EC6D8),
    ),
    'photo_04': VelvetSilkPalette(
      primary: Color(0xFF243D48),
      secondary: Color(0xFF473A42),
      highlight: Color(0xFFB8D0D8),
    ),
    'photo_05': VelvetSilkPalette(
      primary: Color(0xFF2D3D47),
      secondary: Color(0xFF4D393A),
      highlight: Color(0xFFD7C4B8),
    ),
    'photo_06': VelvetSilkPalette(
      primary: Color(0xFF4E2F38),
      secondary: Color(0xFF3B2E3E),
      highlight: Color(0xFFE49EB0),
    ),
    'photo_07': VelvetSilkPalette(
      primary: Color(0xFF533228),
      secondary: Color(0xFF3B2834),
      highlight: Color(0xFFF2B488),
    ),
    'photo_08': VelvetSilkPalette(
      primary: Color(0xFF4A2B36),
      secondary: Color(0xFF272B45),
      highlight: Color(0xFFE9A0A8),
    ),
    'photo_09': VelvetSilkPalette(
      primary: Color(0xFF1B243B),
      secondary: Color(0xFF3A2B3B),
      highlight: Color(0xFFE6B87A),
    ),
  };
}

/// 胶片型号映射辅助（前端只读展示，不依赖后端是否已加字段）。
class FilmExifHelper {
  FilmExifHelper._();

  static const Map<String, String> _exifMap = <String, String>{
    'photo_01': '35mm · Portra 400 · f/4',
    'photo_02': '35mm · Gold 200 · 1/500s',
    'photo_03': '35mm · Ektar 100 · f/8',
    'photo_04': '35mm · Portra 400 · f/2.8',
    'photo_05': '35mm · Portra 400 · f/2',
    'photo_06': '35mm · Portra 800 · f/2',
    'photo_07': '35mm · Gold 200 · 1/250s',
    'photo_08': '35mm · Cinestill 800T · f/2.8',
    'photo_09': '35mm · Cinestill 800T · f/1.4',
  };

  static String tagFor(PhotoItem photo) {
    return _exifMap[photo.id] ?? '35mm · Film';
  }
}

/// 前端精密震动安全桥接：若后端原生 haptics 通道已注册则触发定制波形，否则静默回退系统震动。
class V3HapticsBridge {
  V3HapticsBridge._();

  static const MethodChannel _channel = MethodChannel(
    'couple_photo_prototype/haptics',
  );
  static int _lastSparkleMs = 0;

  static Future<void> trigger(String cue) async {
    if (cue == 'sparkle_charge') {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - _lastSparkleMs < 85) {
        return;
      }
      _lastSparkleMs = now;
    }
    try {
      await _channel.invokeMethod<void>('play', <String, dynamic>{'cue': cue});
    } on MissingPluginException {
      _fallback(cue);
    } on PlatformException {
      _fallback(cue);
    }
  }

  static void _fallback(String cue) {
    switch (cue) {
      case 'magnetic_snap':
      case 'polaroid_drop':
        HapticFeedback.mediumImpact();
      case 'glass_switch':
        HapticFeedback.selectionClick();
      default:
        HapticFeedback.lightImpact();
    }
  }
}
