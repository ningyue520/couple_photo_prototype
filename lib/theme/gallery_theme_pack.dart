import 'package:material_ui/material_ui.dart';

/// 《与你同框》V7.0 五套五维深度主题标识：
/// 覆盖暖调、清爽冷调、自然森系、温润暗房、极简瓷白，严禁大红大紫、科技蓝与暧昧感。
enum GalleryThemeId {
  warmPaper('warm_paper', '午后暖纸', '宣纸棉麻 · 温润相纸', isDark: false),
  seaSalt('sea_salt', '海盐晴空', '晴空海雾 · 清透邮简', isDark: false),
  teaHerb('tea_herb', '山野茶笺', '浅宣茶绿 · 标本双框', isDark: false),
  eveningCinema('evening_cinema', '晚风映室', '暖炭暗房 · 35mm胶片', isDark: true),
  porcelain('porcelain', '釉白画集', '瓷白卡纸 · 极简策展', isDark: false);

  const GalleryThemeId(
    this.storageValue,
    this.label,
    this.subtitle, {
    required this.isDark,
  });

  final String storageValue;
  final String label;
  final String subtitle;
  final bool isDark;

  static GalleryThemeId fromStorage(String? raw) {
    for (final value in GalleryThemeId.values) {
      if (value.storageValue == raw) return value;
    }
    return GalleryThemeId.warmPaper;
  }
}

/// 维度一：背景表面材质纹理类型。
enum GallerySurfaceTexture {
  cottonPaper,
  seaMistLinen,
  handmadeFiber,
  filmGrainDark,
  porcelainMatte,
}

/// 维度二：照片装裱相框结构风格。
enum GalleryFrameStyle {
  classicPaperBorder,
  postcardTape,
  specimenDoubleLine,
  cinema35mm,
  galleryRecessedMat,
}

/// 维度三：轻卡片与书签形态风格。
enum GalleryTagStyle {
  foldedLetter,
  seaPostmark,
  herbBookmark,
  cinemaTicket,
  exhibitionTag,
}

/// 维度四 & 五：单套深度主题的完整五维实质差异配置包。
class GalleryThemePack {
  const GalleryThemePack({
    required this.id,
    required this.isDark,
    required this.canvasBase,
    required this.paperSurface,
    required this.cardSurface,
    required this.surfaceSecondary,
    required this.textPrimary,
    required this.textSecondary,
    required this.accent,
    required this.secondaryAccent,
    required this.dangerColor,
    required this.controlActiveBg,
    required this.controlActiveFg,
    required this.glassFill,
    required this.glassFillElevated,
    required this.cardBorder,
    required this.cardRadius,
    required this.photoRadius,
    required this.surfaceTexture,
    required this.frameStyle,
    required this.tagStyle,
    required this.titleLetterSpacing,
    required this.motionSpring,
    required this.switchDuration,
    required this.switchCurve,
  });

  final GalleryThemeId id;
  final bool isDark;
  final Color canvasBase;
  final Color paperSurface;
  final Color cardSurface;
  final Color surfaceSecondary;
  final Color textPrimary;
  final Color textSecondary;
  final Color accent;
  final Color secondaryAccent;
  final Color dangerColor;
  final Color controlActiveBg;
  final Color controlActiveFg;
  final Color glassFill;
  final Color glassFillElevated;
  final Color cardBorder;
  final double cardRadius;
  final double photoRadius;
  final GallerySurfaceTexture surfaceTexture;
  final GalleryFrameStyle frameStyle;
  final GalleryTagStyle tagStyle;
  final double titleLetterSpacing;
  final SpringDescription motionSpring;
  final Duration switchDuration;
  final Curve switchCurve;

  String get label => id.label;
  String get subtitle => id.subtitle;

  static const GalleryThemePack warmPaper = GalleryThemePack(
    id: GalleryThemeId.warmPaper,
    isDark: false,
    canvasBase: Color(0xFFFAF6F0),
    paperSurface: Color(0xFFFFFDF9),
    cardSurface: Color(0xF5FFFDF9),
    surfaceSecondary: Color(0xFFF1E9DF),
    textPrimary: Color(0xFF241F1B),
    textSecondary: Color(0xFF786E65),
    accent: Color(0xFFB0786D),
    secondaryAccent: Color(0xFFC9B199),
    dangerColor: Color(0xFFB83B4E),
    controlActiveBg: Color(0xFF241F1B),
    controlActiveFg: Color(0xFFFAF6F0),
    glassFill: Color(0xCCFFFDF9),
    glassFillElevated: Color(0xF4FCF8F2),
    cardBorder: Color(0x18241F1B),
    cardRadius: 22.0,
    photoRadius: 14.0,
    surfaceTexture: GallerySurfaceTexture.cottonPaper,
    frameStyle: GalleryFrameStyle.classicPaperBorder,
    tagStyle: GalleryTagStyle.foldedLetter,
    titleLetterSpacing: 1.4,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 260.0, damping: 24.0),
    switchDuration: Duration(milliseconds: 280),
    switchCurve: Curves.easeOutCubic,
  );

  static const GalleryThemePack seaSalt = GalleryThemePack(
    id: GalleryThemeId.seaSalt,
    isDark: false,
    canvasBase: Color(0xFFF4F7F8),
    paperSurface: Color(0xFFFFFFFF),
    cardSurface: Color(0xF5FFFFFF),
    surfaceSecondary: Color(0xFFE9EFF2),
    textPrimary: Color(0xFF1F2A30),
    textSecondary: Color(0xFF687882),
    accent: Color(0xFF6B8A9E),
    secondaryAccent: Color(0xFFC5B398),
    dangerColor: Color(0xFFB64957),
    controlActiveBg: Color(0xFF1F2A30),
    controlActiveFg: Color(0xFFF4F7F8),
    glassFill: Color(0xCEFFFFFF),
    glassFillElevated: Color(0xF4F9FBFC),
    cardBorder: Color(0x161F2A30),
    cardRadius: 24.0,
    photoRadius: 18.0,
    surfaceTexture: GallerySurfaceTexture.seaMistLinen,
    frameStyle: GalleryFrameStyle.postcardTape,
    tagStyle: GalleryTagStyle.seaPostmark,
    titleLetterSpacing: 1.8,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 340.0, damping: 22.0),
    switchDuration: Duration(milliseconds: 240),
    switchCurve: Curves.easeOutCubic,
  );

  static const GalleryThemePack teaHerb = GalleryThemePack(
    id: GalleryThemeId.teaHerb,
    isDark: false,
    canvasBase: Color(0xFFF4F6F1),
    paperSurface: Color(0xFFFBFBF7),
    cardSurface: Color(0xF5FBFBF7),
    surfaceSecondary: Color(0xFFEAEFE5),
    textPrimary: Color(0xFF232B24),
    textSecondary: Color(0xFF677368),
    accent: Color(0xFF6E8570),
    secondaryAccent: Color(0xFFA38B73),
    dangerColor: Color(0xFFB54D54),
    controlActiveBg: Color(0xFF232B24),
    controlActiveFg: Color(0xFFF4F6F1),
    glassFill: Color(0xCCFBFBF7),
    glassFillElevated: Color(0xF4F7F9F4),
    cardBorder: Color(0x18232B24),
    cardRadius: 20.0,
    photoRadius: 12.0,
    surfaceTexture: GallerySurfaceTexture.handmadeFiber,
    frameStyle: GalleryFrameStyle.specimenDoubleLine,
    tagStyle: GalleryTagStyle.herbBookmark,
    titleLetterSpacing: 1.5,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 240.0, damping: 25.0),
    switchDuration: Duration(milliseconds: 300),
    switchCurve: Curves.easeInOutCubic,
  );

  static const GalleryThemePack eveningCinema = GalleryThemePack(
    id: GalleryThemeId.eveningCinema,
    isDark: true,
    canvasBase: Color(0xFF161513),
    paperSurface: Color(0xFF211E1B),
    cardSurface: Color(0xD9201D1A),
    surfaceSecondary: Color(0xFF27221E),
    textPrimary: Color(0xFFEFEAE2),
    textSecondary: Color(0xFF9E958A),
    accent: Color(0xFFB8986E),
    secondaryAccent: Color(0xFF8D7E6E),
    dangerColor: Color(0xFFE07A86),
    controlActiveBg: Color(0xFFEFEAE2),
    controlActiveFg: Color(0xFF161412),
    glassFill: Color(0x981A1715),
    glassFillElevated: Color(0xEA211E1B),
    cardBorder: Color(0x1FEFEAE2),
    cardRadius: 18.0,
    photoRadius: 10.0,
    surfaceTexture: GallerySurfaceTexture.filmGrainDark,
    frameStyle: GalleryFrameStyle.cinema35mm,
    tagStyle: GalleryTagStyle.cinemaTicket,
    titleLetterSpacing: 2.0,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 210.0, damping: 26.0),
    switchDuration: Duration(milliseconds: 300),
    switchCurve: Curves.easeOutCubic,
  );

  static const GalleryThemePack porcelain = GalleryThemePack(
    id: GalleryThemeId.porcelain,
    isDark: false,
    canvasBase: Color(0xFFF8F7F5),
    paperSurface: Color(0xFFFFFFFF),
    cardSurface: Color(0xF7FFFFFF),
    surfaceSecondary: Color(0xFFEEECE8),
    textPrimary: Color(0xFF1E1E1D),
    textSecondary: Color(0xFF73726E),
    accent: Color(0xFF8C6A5B),
    secondaryAccent: Color(0xFF696C6A),
    dangerColor: Color(0xFFB04450),
    controlActiveBg: Color(0xFF1E1E1D),
    controlActiveFg: Color(0xFFF8F7F5),
    glassFill: Color(0xD4FFFFFF),
    glassFillElevated: Color(0xF6FAF9F7),
    cardBorder: Color(0x161E1E1D),
    cardRadius: 14.0,
    photoRadius: 8.0,
    surfaceTexture: GallerySurfaceTexture.porcelainMatte,
    frameStyle: GalleryFrameStyle.galleryRecessedMat,
    tagStyle: GalleryTagStyle.exhibitionTag,
    titleLetterSpacing: 1.2,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 320.0, damping: 30.0),
    switchDuration: Duration(milliseconds: 220),
    switchCurve: Curves.easeOutCubic,
  );

  static const List<GalleryThemePack> all = <GalleryThemePack>[
    warmPaper,
    seaSalt,
    teaHerb,
    eveningCinema,
    porcelain,
  ];

  static GalleryThemePack of(GalleryThemeId id) => switch (id) {
    GalleryThemeId.warmPaper => warmPaper,
    GalleryThemeId.seaSalt => seaSalt,
    GalleryThemeId.teaHerb => teaHerb,
    GalleryThemeId.eveningCinema => eveningCinema,
    GalleryThemeId.porcelain => porcelain,
  };
}
