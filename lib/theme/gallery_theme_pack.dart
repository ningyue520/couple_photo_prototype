import 'package:material_ui/material_ui.dart';

import 'app_motion.dart';

/// 《与你同框》V7.1 五套五维深度主题标识：
/// 覆盖午后暖纸、海盐晴空、山野茶笺、晚风映室、釉白画集五种迥异实体材质与装帧骨骼，
/// 严禁大红大紫、科技蓝与暧昧感。
enum GalleryThemeId {
  warmPaper('warm_paper', '午后暖纸', '燕麦亚麻 · 拍立得纸', isDark: false),
  seaSalt('sea_salt', '海盐晴空', '晴雾浅蓝 · 邮简插角', isDark: false),
  teaHerb('tea_herb', '山野茶笺', '宣竹浅茶 · 宋刻双框', isDark: false),
  eveningCinema('evening_cinema', '晚风映室', '暖炭暗房 · 35mm胶片', isDark: true),
  porcelain('porcelain', '釉白画集', '冷灰石膏 · 展墙直角', isDark: false);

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

/// 维度四：分类栏选中态装帧指示样式。
enum GalleryCategoryIndicatorStyle {
  terracottaUnderline,
  seaPostcardCapsule,
  herbBracketLabel,
  cinemaGoldLine,
  porcelainSolidBox,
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
    required this.onAccent,
    required this.secondaryAccent,
    required this.dangerColor,
    required this.controlActiveBg,
    required this.controlActiveFg,
    required this.glassFill,
    required this.glassFillElevated,
    required this.cardBorder,
    required this.cardRadius,
    required this.photoRadius,
    required this.dockRadius,
    required this.usesHardEditorialOutline,
    required this.shadowStrength,
    required this.cardBorderWidth,
    required this.showHeaderSeal,
    required this.showHeaderEditorialRule,
    required this.surfaceTexture,
    required this.frameStyle,
    required this.tagStyle,
    required this.categoryIndicatorStyle,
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
  final Color onAccent;
  final Color secondaryAccent;
  final Color dangerColor;
  final Color controlActiveBg;
  final Color controlActiveFg;
  final Color glassFill;
  final Color glassFillElevated;
  final Color cardBorder;
  final double cardRadius;
  final double photoRadius;
  final double dockRadius;
  final bool usesHardEditorialOutline;
  final double shadowStrength;
  final double cardBorderWidth;
  final bool showHeaderSeal;
  final bool showHeaderEditorialRule;
  final GallerySurfaceTexture surfaceTexture;
  final GalleryFrameStyle frameStyle;
  final GalleryTagStyle tagStyle;
  final GalleryCategoryIndicatorStyle categoryIndicatorStyle;
  final double titleLetterSpacing;
  final SpringDescription motionSpring;
  final Duration switchDuration;
  final Curve switchCurve;

  String get label => id.label;
  String get subtitle => id.subtitle;

  /// 胶囊/按钮辅助圆角：圆润主题保持大圆胶囊，书签/暗房主题呈温润方圆，建筑展墙风呈微直角。
  double get controlPillRadius =>
      dockRadius >= 24.0 ? 999.0 : (dockRadius * 0.75).clamp(3.0, 12.0);

  /// 尊重系统无障碍「减少动态效果」的主题形变过渡时长。
  Duration effectiveSwitchDuration(BuildContext context) =>
      AppMotion.reduceMotionOf(context) ? Duration.zero : switchDuration;

  /// 山野茶笺刊头「同框」小方印深茶墨字色（WCAG AA >= 4.5:1）。
  static const Color teaHerbSealInk = Color(0xFF425A44);

  /// 午后暖纸：燕麦亚麻画布（S≈9.6%）+ 温润亮白拍立得相纸 + 沉静暖陶点缀（对比度 >= 4.5:1）。
  static const GalleryThemePack warmPaper = GalleryThemePack(
    id: GalleryThemeId.warmPaper,
    isDark: false,
    canvasBase: Color(0xFFEFE6D8),
    paperSurface: Color(0xFFFDFBF7),
    cardSurface: Color(0xF8FDFBF7),
    surfaceSecondary: Color(0xFFE4D8C7),
    textPrimary: Color(0xFF241E19),
    textSecondary: Color(0xFF72665B),
    accent: Color(0xFF8C5A4F),
    onAccent: Colors.white,
    secondaryAccent: Color(0xFFC2A586),
    dangerColor: Color(0xFFB83B4E),
    controlActiveBg: Color(0xFF241E19),
    controlActiveFg: Color(0xFFFDFBF7),
    glassFill: Color(0xD8FDFBF7),
    glassFillElevated: Color(0xF5FBF6EE),
    cardBorder: Color(0x20241E19),
    cardRadius: 20.0,
    photoRadius: 12.0,
    dockRadius: 28.0,
    usesHardEditorialOutline: false,
    shadowStrength: 1.0,
    cardBorderWidth: 0.8,
    showHeaderSeal: false,
    showHeaderEditorialRule: false,
    surfaceTexture: GallerySurfaceTexture.cottonPaper,
    frameStyle: GalleryFrameStyle.classicPaperBorder,
    tagStyle: GalleryTagStyle.foldedLetter,
    categoryIndicatorStyle: GalleryCategoryIndicatorStyle.terracottaUnderline,
    titleLetterSpacing: 1.4,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 260.0, damping: 24.0),
    switchDuration: Duration(milliseconds: 280),
    switchCurve: Curves.easeOutCubic,
  );

  /// 海盐晴空：晴雾浅灰蓝画布（S≈6.2%）+ 24px 大圆角清透白卡 + 10px 贴合插角相窗 + 邮戳。
  static const GalleryThemePack seaSalt = GalleryThemePack(
    id: GalleryThemeId.seaSalt,
    isDark: false,
    canvasBase: Color(0xFFE4EEF3),
    paperSurface: Color(0xFFFAFCFD),
    cardSurface: Color(0xF8FAFCFD),
    surfaceSecondary: Color(0xFFD7E5EC),
    textPrimary: Color(0xFF1D2930),
    textSecondary: Color(0xFF4E606B),
    accent: Color(0xFF5C7E94),
    onAccent: Colors.white,
    secondaryAccent: Color(0xFFBFA889),
    dangerColor: Color(0xFFB64957),
    controlActiveBg: Color(0xFF1D2930),
    controlActiveFg: Color(0xFFFAFCFD),
    glassFill: Color(0xD8FAFCFD),
    glassFillElevated: Color(0xF5F5FAFC),
    cardBorder: Color(0x225C7E94),
    cardRadius: 24.0,
    photoRadius: 10.0,
    dockRadius: 28.0,
    usesHardEditorialOutline: false,
    shadowStrength: 0.72,
    cardBorderWidth: 0.85,
    showHeaderSeal: false,
    showHeaderEditorialRule: false,
    surfaceTexture: GallerySurfaceTexture.seaMistLinen,
    frameStyle: GalleryFrameStyle.postcardTape,
    tagStyle: GalleryTagStyle.seaPostmark,
    categoryIndicatorStyle: GalleryCategoryIndicatorStyle.seaPostcardCapsule,
    titleLetterSpacing: 1.8,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 340.0, damping: 22.0),
    switchDuration: Duration(milliseconds: 240),
    switchCurve: Curves.easeOutCubic,
  );

  /// 山野茶笺：宣竹浅茶画布（S≈5.1%）+ 10px 宋刻双栏装帧框 + 刊头方印与古籍括弧。
  static const GalleryThemePack teaHerb = GalleryThemePack(
    id: GalleryThemeId.teaHerb,
    isDark: false,
    canvasBase: Color(0xFFE5ECE0),
    paperSurface: Color(0xFFF9FAF5),
    cardSurface: Color(0xF7F9FAF5),
    surfaceSecondary: Color(0xFFD7E2D0),
    textPrimary: Color(0xFF212A22),
    textSecondary: Color(0xFF5E6B5F),
    accent: Color(0xFF5D775F),
    onAccent: Colors.white,
    secondaryAccent: Color(0xFF9A7F63),
    dangerColor: Color(0xFFB54D54),
    controlActiveBg: Color(0xFF212A22),
    controlActiveFg: Color(0xFFF9FAF5),
    glassFill: Color(0xD8F9FAF5),
    glassFillElevated: Color(0xF5F4F7F0),
    cardBorder: Color(0x4A5D775F),
    cardRadius: 10.0,
    photoRadius: 6.0,
    dockRadius: 12.0,
    usesHardEditorialOutline: false,
    shadowStrength: 0.58,
    cardBorderWidth: 1.2,
    showHeaderSeal: true,
    showHeaderEditorialRule: false,
    surfaceTexture: GallerySurfaceTexture.handmadeFiber,
    frameStyle: GalleryFrameStyle.specimenDoubleLine,
    tagStyle: GalleryTagStyle.herbBookmark,
    categoryIndicatorStyle: GalleryCategoryIndicatorStyle.herbBracketLabel,
    titleLetterSpacing: 1.5,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 240.0, damping: 25.0),
    switchDuration: Duration(milliseconds: 300),
    switchCurve: Curves.easeInOutCubic,
  );

  /// 晚风映室：深胡桃暖炭暗房（S≈16.7%）+ 8px 35mm 齿孔胶片框 + 暖金微描边（深炭 onAccent 对比度 7.6:1）。
  static const GalleryThemePack eveningCinema = GalleryThemePack(
    id: GalleryThemeId.eveningCinema,
    isDark: true,
    canvasBase: Color(0xFF181614),
    paperSurface: Color(0xFF25211D),
    cardSurface: Color(0xEB25211D),
    surfaceSecondary: Color(0xFF2E2924),
    textPrimary: Color(0xFFF0EAE1),
    textSecondary: Color(0xFFA3998C),
    accent: Color(0xFFC6A272),
    onAccent: Color(0xFF181614),
    secondaryAccent: Color(0xFF8F7C67),
    dangerColor: Color(0xFFE07A86),
    controlActiveBg: Color(0xFFF0EAE1),
    controlActiveFg: Color(0xFF181614),
    glassFill: Color(0xC2211D19),
    glassFillElevated: Color(0xF225211D),
    cardBorder: Color(0x42C6A272),
    cardRadius: 8.0,
    photoRadius: 4.0,
    dockRadius: 12.0,
    usesHardEditorialOutline: false,
    shadowStrength: 1.15,
    cardBorderWidth: 0.9,
    showHeaderSeal: false,
    showHeaderEditorialRule: false,
    surfaceTexture: GallerySurfaceTexture.filmGrainDark,
    frameStyle: GalleryFrameStyle.cinema35mm,
    tagStyle: GalleryTagStyle.cinemaTicket,
    categoryIndicatorStyle: GalleryCategoryIndicatorStyle.cinemaGoldLine,
    titleLetterSpacing: 2.0,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 210.0, damping: 26.0),
    switchDuration: Duration(milliseconds: 300),
    switchCurve: Curves.easeOutCubic,
  );

  /// 釉白画集（美术馆建筑风）：冷灰石膏画布（S≈1.7%）+ 3px 建筑微直角 + 零弥散糊影 1px 石墨实线立骨。
  static const GalleryThemePack porcelain = GalleryThemePack(
    id: GalleryThemeId.porcelain,
    isDark: false,
    canvasBase: Color(0xFFEAEAE6),
    paperSurface: Color(0xFFFFFFFF),
    cardSurface: Color(0xFCFFFFFF),
    surfaceSecondary: Color(0xFFDFDFDA),
    textPrimary: Color(0xFF1A1A19),
    textSecondary: Color(0xFF666662),
    accent: Color(0xFF6E5649),
    onAccent: Colors.white,
    secondaryAccent: Color(0xFF4B4D4B),
    dangerColor: Color(0xFFB04450),
    controlActiveBg: Color(0xFF1A1A19),
    controlActiveFg: Color(0xFFFFFFFF),
    glassFill: Color(0xF0FFFFFF),
    glassFillElevated: Color(0xFCFFFFFF),
    cardBorder: Color(0xA62B2B29),
    cardRadius: 3.0,
    photoRadius: 2.0,
    dockRadius: 4.0,
    usesHardEditorialOutline: true,
    shadowStrength: 0.0,
    cardBorderWidth: 1.0,
    showHeaderSeal: false,
    showHeaderEditorialRule: true,
    surfaceTexture: GallerySurfaceTexture.porcelainMatte,
    frameStyle: GalleryFrameStyle.galleryRecessedMat,
    tagStyle: GalleryTagStyle.exhibitionTag,
    categoryIndicatorStyle: GalleryCategoryIndicatorStyle.porcelainSolidBox,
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
