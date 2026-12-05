import 'package:material_ui/material_ui.dart';

import 'app_motion.dart';

/// 《与你同框》V7.2 五套极净 Apple/Muji 60-30-10 纯色主题标识：
/// 覆盖晨光奶白、海盐云白、青瓷浅雾、静夜暖炭、月光冷灰五套低饱和纯色与柔光浮卡体系，
/// 保留原有枚举名与 storageValue 兼容旧版持久化数据。
enum GalleryThemeId {
  warmPaper('warm_paper', '晨光奶白', '暖白纯色 · 柔光浮卡', isDark: false),
  seaSalt('sea_salt', '海盐云白', '冰雾纯色 · 轻盈清透', isDark: false),
  teaHerb('tea_herb', '青瓷浅雾', '浅竹纯色 · 淡雅静气', isDark: false),
  eveningCinema('evening_cinema', '静夜暖炭', '深炭纯色 · 静谧高光', isDark: true),
  porcelain('porcelain', '月光冷灰', '美术馆灰 · 极简秩序', isDark: false);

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

  /// V9.0-M1 全色板与数值平滑插值（用于手动切主题、昼夜随光切换与跨分类流光过渡，彻底消除 0.5 处的硬跳闪屏）。
  static GalleryThemePack lerp(
    GalleryThemePack a,
    GalleryThemePack b,
    double t,
  ) {
    final v = t.isNaN ? 0.0 : t.clamp(0.0, 1.0);
    if (v <= 0.0005 || identical(a, b)) return a;
    if (v >= 0.9995) return b;
    final pickB = v >= 0.5;
    double lerpNum(double x, double y) => x + (y - x) * v;
    return GalleryThemePack(
      id: pickB ? b.id : a.id,
      isDark: pickB ? b.isDark : a.isDark,
      canvasBase: Color.lerp(a.canvasBase, b.canvasBase, v)!,
      paperSurface: Color.lerp(a.paperSurface, b.paperSurface, v)!,
      cardSurface: Color.lerp(a.cardSurface, b.cardSurface, v)!,
      surfaceSecondary: Color.lerp(a.surfaceSecondary, b.surfaceSecondary, v)!,
      textPrimary: Color.lerp(a.textPrimary, b.textPrimary, v)!,
      textSecondary: Color.lerp(a.textSecondary, b.textSecondary, v)!,
      accent: Color.lerp(a.accent, b.accent, v)!,
      onAccent: Color.lerp(a.onAccent, b.onAccent, v)!,
      secondaryAccent: Color.lerp(a.secondaryAccent, b.secondaryAccent, v)!,
      dangerColor: Color.lerp(a.dangerColor, b.dangerColor, v)!,
      controlActiveBg: Color.lerp(a.controlActiveBg, b.controlActiveBg, v)!,
      controlActiveFg: Color.lerp(a.controlActiveFg, b.controlActiveFg, v)!,
      glassFill: Color.lerp(a.glassFill, b.glassFill, v)!,
      glassFillElevated:
          Color.lerp(a.glassFillElevated, b.glassFillElevated, v)!,
      cardBorder: Color.lerp(a.cardBorder, b.cardBorder, v)!,
      cardRadius: lerpNum(a.cardRadius, b.cardRadius),
      photoRadius: lerpNum(a.photoRadius, b.photoRadius),
      dockRadius: lerpNum(a.dockRadius, b.dockRadius),
      usesHardEditorialOutline:
          pickB ? b.usesHardEditorialOutline : a.usesHardEditorialOutline,
      shadowStrength: lerpNum(a.shadowStrength, b.shadowStrength),
      cardBorderWidth: lerpNum(a.cardBorderWidth, b.cardBorderWidth),
      showHeaderSeal: pickB ? b.showHeaderSeal : a.showHeaderSeal,
      showHeaderEditorialRule:
          pickB ? b.showHeaderEditorialRule : a.showHeaderEditorialRule,
      surfaceTexture: pickB ? b.surfaceTexture : a.surfaceTexture,
      frameStyle: pickB ? b.frameStyle : a.frameStyle,
      tagStyle: pickB ? b.tagStyle : a.tagStyle,
      categoryIndicatorStyle:
          pickB ? b.categoryIndicatorStyle : a.categoryIndicatorStyle,
      titleLetterSpacing: lerpNum(a.titleLetterSpacing, b.titleLetterSpacing),
      motionSpring: pickB ? b.motionSpring : a.motionSpring,
      switchDuration: pickB ? b.switchDuration : a.switchDuration,
      switchCurve: pickB ? b.switchCurve : a.switchCurve,
    );
  }

  /// 晨光奶白（默认）：极净暖白纯色画布 + 纯白柔光浮卡 + 温润深暖炭控件（全色阶 WCAG AA >= 4.9:1）。
  static const GalleryThemePack warmPaper = GalleryThemePack(
    id: GalleryThemeId.warmPaper,
    isDark: false,
    canvasBase: Color(0xFFF7F5F0),
    paperSurface: Color(0xFFFFFFFF),
    cardSurface: Color(0xFFFFFFFF),
    surfaceSecondary: Color(0xFFEFECE6),
    textPrimary: Color(0xFF2F2A26),
    textSecondary: Color(0xFF6B635D),
    accent: Color(0xFF7B5F4E),
    onAccent: Color(0xFFFFFFFF),
    secondaryAccent: Color(0xFFC8B8A6),
    dangerColor: Color(0xFFB1394B),
    controlActiveBg: Color(0xFF332E2A),
    controlActiveFg: Color(0xFFFAF8F5),
    glassFill: Color(0xEBF7F5F0),
    glassFillElevated: Color(0xFCFFFFFF),
    cardBorder: Color(0x102F2A26),
    cardRadius: 22.0,
    photoRadius: 14.0,
    dockRadius: 28.0,
    usesHardEditorialOutline: false,
    shadowStrength: 0.72,
    cardBorderWidth: 0.6,
    showHeaderSeal: false,
    showHeaderEditorialRule: false,
    surfaceTexture: GallerySurfaceTexture.cottonPaper,
    frameStyle: GalleryFrameStyle.classicPaperBorder,
    tagStyle: GalleryTagStyle.foldedLetter,
    categoryIndicatorStyle: GalleryCategoryIndicatorStyle.terracottaUnderline,
    titleLetterSpacing: 0.4,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 260.0, damping: 24.0),
    switchDuration: Duration(milliseconds: 280),
    switchCurve: Curves.easeOutCubic,
  );

  /// 海盐云白：冰雾纯色画布 + 轻盈清透纯白浮卡（全色阶 WCAG AA >= 4.9:1）。
  static const GalleryThemePack seaSalt = GalleryThemePack(
    id: GalleryThemeId.seaSalt,
    isDark: false,
    canvasBase: Color(0xFFF1F5F8),
    paperSurface: Color(0xFFFFFFFF),
    cardSurface: Color(0xFFFFFFFF),
    surfaceSecondary: Color(0xFFE5EDF2),
    textPrimary: Color(0xFF24313B),
    textSecondary: Color(0xFF586672),
    accent: Color(0xFF4E677A),
    onAccent: Color(0xFFFFFFFF),
    secondaryAccent: Color(0xFFB8C8D4),
    dangerColor: Color(0xFFA64350),
    controlActiveBg: Color(0xFF2C3B47),
    controlActiveFg: Color(0xFFF7FAFC),
    glassFill: Color(0xEBF1F5F8),
    glassFillElevated: Color(0xFCFFFFFF),
    cardBorder: Color(0x1224313B),
    cardRadius: 22.0,
    photoRadius: 14.0,
    dockRadius: 28.0,
    usesHardEditorialOutline: false,
    shadowStrength: 0.65,
    cardBorderWidth: 0.6,
    showHeaderSeal: false,
    showHeaderEditorialRule: false,
    surfaceTexture: GallerySurfaceTexture.seaMistLinen,
    frameStyle: GalleryFrameStyle.postcardTape,
    tagStyle: GalleryTagStyle.seaPostmark,
    categoryIndicatorStyle: GalleryCategoryIndicatorStyle.seaPostcardCapsule,
    titleLetterSpacing: 0.4,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 320.0, damping: 24.0),
    switchDuration: Duration(milliseconds: 240),
    switchCurve: Curves.easeOutCubic,
  );

  /// 青瓷浅雾：浅竹纯色画布 + 淡雅静气纯白浮卡（全色阶 WCAG AA >= 4.9:1）。
  static const GalleryThemePack teaHerb = GalleryThemePack(
    id: GalleryThemeId.teaHerb,
    isDark: false,
    canvasBase: Color(0xFFF2F5F0),
    paperSurface: Color(0xFFFFFFFF),
    cardSurface: Color(0xFFFFFFFF),
    surfaceSecondary: Color(0xFFE6ECE3),
    textPrimary: Color(0xFF27322A),
    textSecondary: Color(0xFF59675D),
    accent: Color(0xFF526958),
    onAccent: Color(0xFFFFFFFF),
    secondaryAccent: Color(0xFFBAC8BC),
    dangerColor: Color(0xFFA2454B),
    controlActiveBg: Color(0xFF2E3B32),
    controlActiveFg: Color(0xFFF7FAF7),
    glassFill: Color(0xEBF2F5F0),
    glassFillElevated: Color(0xFCFFFFFF),
    cardBorder: Color(0x1227322A),
    cardRadius: 22.0,
    photoRadius: 14.0,
    dockRadius: 28.0,
    usesHardEditorialOutline: false,
    shadowStrength: 0.65,
    cardBorderWidth: 0.6,
    showHeaderSeal: false,
    showHeaderEditorialRule: false,
    surfaceTexture: GallerySurfaceTexture.handmadeFiber,
    frameStyle: GalleryFrameStyle.specimenDoubleLine,
    tagStyle: GalleryTagStyle.herbBookmark,
    categoryIndicatorStyle: GalleryCategoryIndicatorStyle.herbBracketLabel,
    titleLetterSpacing: 0.4,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 250.0, damping: 25.0),
    switchDuration: Duration(milliseconds: 280),
    switchCurve: Curves.easeOutCubic,
  );

  /// 静夜暖炭：深炭纯色画布 + 静谧高光暖炭浮卡（深炭 onAccent 对比度 7.98:1，dangerColor 5.43:1）。
  static const GalleryThemePack eveningCinema = GalleryThemePack(
    id: GalleryThemeId.eveningCinema,
    isDark: true,
    canvasBase: Color(0xFF171615),
    paperSurface: Color(0xFF22201E),
    cardSurface: Color(0xFF22201E),
    surfaceSecondary: Color(0xFF2D2A27),
    textPrimary: Color(0xFFF2EEE8),
    textSecondary: Color(0xFFA59E96),
    accent: Color(0xFFC9A97E),
    onAccent: Color(0xFF1A1816),
    secondaryAccent: Color(0xFF7E6E5D),
    dangerColor: Color(0xFFE28590),
    controlActiveBg: Color(0xFFEAE4DC),
    controlActiveFg: Color(0xFF1E1C1A),
    glassFill: Color(0xE022201E),
    glassFillElevated: Color(0xF5292624),
    cardBorder: Color(0x18F2EEE8),
    cardRadius: 22.0,
    photoRadius: 14.0,
    dockRadius: 28.0,
    usesHardEditorialOutline: false,
    shadowStrength: 0.85,
    cardBorderWidth: 0.6,
    showHeaderSeal: false,
    showHeaderEditorialRule: false,
    surfaceTexture: GallerySurfaceTexture.filmGrainDark,
    frameStyle: GalleryFrameStyle.cinema35mm,
    tagStyle: GalleryTagStyle.cinemaTicket,
    categoryIndicatorStyle: GalleryCategoryIndicatorStyle.cinemaGoldLine,
    titleLetterSpacing: 0.4,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 220.0, damping: 26.0),
    switchDuration: Duration(milliseconds: 280),
    switchCurve: Curves.easeOutCubic,
  );

  /// 月光冷灰：美术馆极净冷灰纯色画布 + 柔光浮卡（全色阶 WCAG AA >= 4.9:1）。
  static const GalleryThemePack porcelain = GalleryThemePack(
    id: GalleryThemeId.porcelain,
    isDark: false,
    canvasBase: Color(0xFFF3F3F5),
    paperSurface: Color(0xFFFFFFFF),
    cardSurface: Color(0xFFFFFFFF),
    surfaceSecondary: Color(0xFFE8E8EC),
    textPrimary: Color(0xFF25262A),
    textSecondary: Color(0xFF61626A),
    accent: Color(0xFF5E626E),
    onAccent: Color(0xFFFFFFFF),
    secondaryAccent: Color(0xFFC2C4CC),
    dangerColor: Color(0xFFA5404B),
    controlActiveBg: Color(0xFF2E3036),
    controlActiveFg: Color(0xFFF8F8FA),
    glassFill: Color(0xEBF3F3F5),
    glassFillElevated: Color(0xFCFFFFFF),
    cardBorder: Color(0x1425262A),
    cardRadius: 20.0,
    photoRadius: 12.0,
    dockRadius: 26.0,
    usesHardEditorialOutline: false,
    shadowStrength: 0.58,
    cardBorderWidth: 0.6,
    showHeaderSeal: false,
    showHeaderEditorialRule: false,
    surfaceTexture: GallerySurfaceTexture.porcelainMatte,
    frameStyle: GalleryFrameStyle.galleryRecessedMat,
    tagStyle: GalleryTagStyle.exhibitionTag,
    categoryIndicatorStyle: GalleryCategoryIndicatorStyle.porcelainSolidBox,
    titleLetterSpacing: 0.4,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 300.0, damping: 28.0),
    switchDuration: Duration(milliseconds: 240),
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
